import Foundation

/// FLV with AAC or MP3 audio: the tags around a stretch are found from the file size and the time stamps.
nonisolated final class FLVAudio: ContainerAudio, @unchecked Sendable {
    private struct Tag {
        var type: UInt8
        var size: Int
        var ts: Double
        var body: Int
        var next: Int
    }

    private let ranges: HTTPRanges
    let duration: Double
    private let size: Int64
    private let firstTs: Double
    private let aac: AACConfig?

    private init(ranges: HTTPRanges, duration: Double, size: Int64, firstTs: Double, aac: AACConfig?) {
        self.ranges = ranges
        self.duration = duration
        self.size = size
        self.firstTs = firstTs
        self.aac = aac
    }

    private static func tag(_ b: [UInt8], _ i: Int) -> Tag? {
        guard i >= 0, i + 15 <= b.count else { return nil }
        let type = b[i]
        guard type == 8 || type == 9 || type == 18 else { return nil }
        guard b[i + 8] == 0, b[i + 9] == 0, b[i + 10] == 0 else { return nil }
        let size = Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
        guard i + 15 + size <= b.count, Int(Bytes.u32(b, i + 11 + size)) == 11 + size else { return nil }
        let ms = Int(Int32(bitPattern: UInt32(b[i + 7]) << 24 | UInt32(b[i + 4]) << 16 | UInt32(b[i + 5]) << 8 | UInt32(b[i + 6])))
        return Tag(type: type, size: size, ts: Double(ms) / 1000, body: i + 11, next: i + 15 + size)
    }

    static func open(ranges: HTTPRanges, head: [UInt8]) async throws -> FLVAudio {
        let size = try await ranges.size()
        guard head.count > 9 else { throw ContainerError.unsupported("short") }
        var firstTs: Double?
        var asc: [UInt8]?
        var kind = ""
        var i = Int(Bytes.u32(head, 5)) + 4
        for _ in 0..<400 {
            guard let t = tag(head, i) else { break }
            if firstTs == nil { firstTs = t.ts }
            if t.type == 8, t.size > 1 {
                let fmt = Int(head[t.body] >> 4)
                if fmt == 10 {
                    kind = "aac"
                    if head[t.body + 1] == 0 { asc = Array(head[(t.body + 2)..<(t.body + t.size)]) }
                } else if fmt == 2 {
                    kind = "mp3"
                } else if kind.isEmpty {
                    kind = "other:\(fmt)"
                }
            }
            i = t.next
        }
        guard kind == "aac" || kind == "mp3" else { throw ContainerError.unsupported("flv audio \(kind)") }
        var cfg: AACConfig?
        if kind == "aac" {
            guard let asc, let c = AACConfig(asc: asc) else { throw ContainerError.unsupported("aac without config") }
            cfg = c
        }
        let end = try await ranges.get(max(0, size - 4), size - 1).bytes
        let back = Int64(Bytes.u32(end, 0))
        let lastTag = try await ranges.get(size - 4 - back, size - 1).bytes
        guard let lt = tag(lastTag, 0), let firstTs else { throw ContainerError.unsupported("no times") }
        let duration = lt.ts - firstTs
        guard duration >= 60 else { throw ContainerError.unsupported("short") }
        return FLVAudio(ranges: ranges, duration: duration, size: size, firstTs: firstTs, aac: cfg)
    }

    func read(t0: Double, seconds: Double) async throws -> AudioChunk? {
        let rate = Double(size) / duration
        let secs = min(seconds, (Double(ContainerSniffer.budget) / rate).rounded(.down))
        if secs < 40 { return nil }
        let from = Int64(rate * t0)
        let to = min(size - 1, from + Int64((rate * secs * 1.05).rounded(.up)))
        let b = try await ranges.get(from, to).bytes
        var start = -1
        var at = 0
        while at < min(b.count - 15, 400_000) {
            if let a = Self.tag(b, at), a.next >= b.count || [8, 9, 18].contains(b[a.next]) { start = at; break }
            at += 1
        }
        guard start >= 0 else { return nil }
        var out: [UInt8] = []
        var first: Double?
        var pos = start
        while let tag = Self.tag(b, pos) {
            if tag.type == 8, tag.size > 1 {
                let f = Int(b[tag.body] >> 4)
                if f == 2, aac == nil {
                    out += b[(tag.body + 1)..<(tag.body + tag.size)]
                    if first == nil { first = tag.ts }
                } else if f == 10, let aac, b[tag.body + 1] == 1 {
                    let raw = b[(tag.body + 2)..<(tag.body + tag.size)]
                    out += aac.adts(raw.count)
                    out += raw
                    if first == nil { first = tag.ts }
                }
            }
            pos = tag.next
        }
        guard let first, !out.isEmpty else { return nil }
        return AudioChunk(audio: aac == nil ? .mpeg(out) : .adts(out), startTime: first - firstTs)
    }
}

/// AVI with MP3 or AAC audio: the index at the end (idx1) lists every chunk, so the audio chunks of a stretch are picked out of the
/// bytes around them.
nonisolated final class AVIAudio: ContainerAudio, @unchecked Sendable {
    private struct Chunk {
        var off: Int64
        var len: Int
        var time: Double
    }

    private let ranges: HTTPRanges
    let duration: Double
    private let chunks: [Chunk]
    private let moviAt: Int64
    private let relative: Bool
    private let aac: AACConfig?

    private init(ranges: HTTPRanges, duration: Double, chunks: [Chunk], moviAt: Int64, relative: Bool, aac: AACConfig?) {
        self.ranges = ranges
        self.duration = duration
        self.chunks = chunks
        self.moviAt = moviAt
        self.relative = relative
        self.aac = aac
    }

    private struct Stream {
        var index = 0
        var type = ""
        var scale = 1
        var rate = 1
        var sampleSize = 0
        var tag = 0
        var extra: [UInt8] = []
    }

    static func open(ranges: HTTPRanges, head: [UInt8]) async throws -> AVIAudio {
        var streams: [Stream] = []
        var moviAt = -1
        var moviSize = 0
        func walk(_ from: Int, _ to: Int) {
            var p = from
            while p + 8 <= to, p + 12 <= head.count {
                let id = Bytes.ascii(head, p, p + 4)
                let sz = Bytes.u32le(head, p + 4)
                if id == "LIST" {
                    let kindId = Bytes.ascii(head, p + 8, p + 12)
                    if kindId == "movi" { moviAt = p + 8; moviSize = sz; return }
                    if kindId == "strl" { streams.append(Stream(index: streams.count)) }
                    walk(p + 12, min(to, p + 8 + sz))
                    if moviAt >= 0 { return }
                } else if id == "strh", !streams.isEmpty, p + 36 <= head.count {
                    streams[streams.count - 1].type = Bytes.ascii(head, p + 8, p + 12)
                    streams[streams.count - 1].scale = Bytes.u32le(head, p + 28)
                    streams[streams.count - 1].rate = Bytes.u32le(head, p + 32)
                    if p + 56 <= head.count { streams[streams.count - 1].sampleSize = Bytes.u32le(head, p + 52) }
                } else if id == "strf", !streams.isEmpty, streams[streams.count - 1].type == "auds", p + 26 <= head.count {
                    streams[streams.count - 1].tag = Bytes.u16le(head, p + 8)
                    let extra = Bytes.u16le(head, p + 24)
                    streams[streams.count - 1].extra = Array(head[(p + 26)..<min(head.count, p + 26 + extra)])
                }
                p += 8 + sz + (sz & 1)
            }
        }
        walk(12, head.count)
        guard let audio = streams.first(where: { $0.type == "auds" }), moviAt >= 0, audio.rate > 0 else { throw ContainerError.unsupported("avi without audio") }
        let isMP3 = audio.tag == 0x55
        let isAAC = [0xFF, 0x1601, 0x00FF].contains(audio.tag)
        guard isMP3 || isAAC else { throw ContainerError.unsupported("avi audio 0x\(String(audio.tag, radix: 16))") }
        var cfg: AACConfig?
        if isAAC {
            guard let c = AACConfig(asc: audio.extra) else { throw ContainerError.unsupported("aac without config") }
            cfg = c
        }
        let tagId = String(format: "%02dwb", audio.index)
        let idxAt = Int64(moviAt - 8 + 8 + moviSize + (moviSize & 1))
        let h = try await ranges.get(idxAt, idxAt + 7).bytes
        guard Bytes.ascii(h, 0, 4) == "idx1" else { throw ContainerError.unsupported("avi without index") }
        let n = Bytes.u32le(h, 4)
        guard n <= 1_500_000 else { throw ContainerError.unsupported("index too large") }
        let ix = try await ranges.get(idxAt + 8, idxAt + 8 + Int64(n) - 1).bytes
        var chunks: [Chunk] = []
        var bytes = 0
        var count = 0
        var k = 0
        while k + 16 <= ix.count {
            defer { k += 16 }
            guard Bytes.ascii(ix, k, k + 4) == tagId else { continue }
            let off = Int64(Bytes.u32le(ix, k + 8))
            let len = Bytes.u32le(ix, k + 12)
            let unit = Double(audio.scale) / Double(audio.rate)
            chunks.append(Chunk(off: off, len: len, time: audio.sampleSize > 0 ? Double(bytes) / Double(audio.sampleSize) * unit : Double(count) * unit))
            bytes += len
            count += 1
        }
        guard let last = chunks.last, let firstChunk = chunks.first else { throw ContainerError.unsupported("no audio chunks") }
        // Offsets are normally counted from the 'movi' tag; some files use the start of the file.
        let probe = try await ranges.get(Int64(moviAt) + firstChunk.off, Int64(moviAt) + firstChunk.off + 3).bytes
        return AVIAudio(ranges: ranges, duration: last.time, chunks: chunks, moviAt: Int64(moviAt), relative: Bytes.ascii(probe, 0, 4) == tagId, aac: cfg)
    }

    private func absolute(_ c: Chunk) -> Int64 { relative ? moviAt + c.off : c.off }

    func read(t0: Double, seconds: Double) async throws -> AudioChunk? {
        var list = chunks.filter { $0.time >= t0 && $0.time < t0 + seconds }
        if list.count < 2 { return nil }
        let budget = Int64(ContainerSniffer.budget)
        let from = absolute(list[0])
        var to = absolute(list[list.count - 1]) + 8 + Int64(list[list.count - 1].len)
        if to - from > budget {
            let cut = Int(Double(list.count) * Double(budget) / Double(to - from))
            if cut < 400 { return nil }
            list = Array(list.prefix(cut))
            to = absolute(list[list.count - 1]) + 8 + Int64(list[list.count - 1].len)
        }
        let b = try await ranges.get(from, to - 1).bytes
        var out: [UInt8] = []
        for c in list {
            let o = Int(absolute(c) - from) + 8
            guard o >= 0, o + c.len <= b.count, c.len > 0 else { continue }
            if let aac { out += aac.adts(c.len) }
            out += b[o..<(o + c.len)]
        }
        guard !out.isEmpty else { return nil }
        return AudioChunk(audio: aac == nil ? .mpeg(out) : .adts(out), startTime: list[0].time)
    }
}
