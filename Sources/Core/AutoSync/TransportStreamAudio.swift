import Foundation

/// Progressive MPEG-TS (ts, m2ts, mts): the bytes of a stretch are found from the file size and the time stamps in the stream, and the
/// audio (AAC in ADTS, or MPEG audio) is cut out of them. AC-3, DTS and other audio fail cleanly.
nonisolated final class TransportStreamAudio: ContainerAudio, @unchecked Sendable {
    private let ranges: HTTPRanges
    let duration: Double
    private let size: Int64
    private let first: Double

    private init(ranges: HTTPRanges, duration: Double, size: Int64, first: Double) {
        self.ranges = ranges
        self.duration = duration
        self.size = size
        self.first = first
    }

    /// Offset of the first packet (the 0x47 sync byte is repeated every 188 bytes).
    private static func sync(_ b: [UInt8], _ from: Int) -> Int {
        var start = from
        while start < 188, !(start + 188 < b.count && b[start] == 0x47 && b[start + 188] == 0x47) {
            start += 1
            if start >= b.count { break }
        }
        return start
    }

    /// Start of the payload of a packet (nil when it has none).
    private static func payload(_ b: [UInt8], _ p: Int) -> Int? {
        let afc = Int(b[p + 3] >> 4) & 3
        if afc == 2 { return nil }
        var at = p + 4
        if afc == 3 { at += 1 + Int(b[at]) }
        return at < p + 188 ? at : nil
    }

    /// Time (seconds) of the first (or last) PES packet start that has a time stamp.
    private static func pts(_ b: [UInt8], last: Bool) -> Double? {
        let start = sync(b, 0)
        var best: Double?
        var p = start
        while p + 188 <= b.count {
            defer { p += 188 }
            guard b[p] == 0x47, b[p + 1] & 0x40 != 0, let at = payload(b, p), at + 14 <= b.count else { continue }
            if b[at] == 0, b[at + 1] == 0, b[at + 2] == 1, b[at + 7] & 0x80 != 0 {
                best = Bytes.pts(b, at + 9)
                if !last { return best }
            }
        }
        return best
    }

    /// The audio elementary stream of the packets, its kind, and the time stamp of its first PES.
    static func demux(_ b: [UInt8]) throws -> (audio: Elementary, firstPts: Double?) {
        func byte(_ i: Int) -> Int { i >= 0 && i < b.count ? Int(b[i]) : 0 }
        var pmtPid = -1, audioPid = -1
        var isAAC = false
        var chunks: [UInt8] = []
        var firstPts: Double?
        var open = false
        var other = ""
        var p = sync(b, 0)
        while p + 188 <= b.count {
            defer { p += 188 }
            guard b[p] == 0x47 else { continue }
            let pusi = b[p + 1] & 0x40 != 0
            let pid = Int(b[p + 1] & 0x1f) << 8 | Int(b[p + 2])
            guard var at = payload(b, p) else { continue }
            if pid == 0, pusi, pmtPid < 0 {
                let t = at + 1 + byte(at)
                let secLen = (byte(t + 1) & 0x0f) << 8 | byte(t + 2)
                var q = t + 8
                while q + 4 <= t + 3 + secLen - 4 {
                    let prog = byte(q) << 8 | byte(q + 1)
                    if prog != 0 { pmtPid = (byte(q + 2) & 0x1f) << 8 | byte(q + 3); break }
                    q += 4
                }
            } else if pid == pmtPid, pusi, audioPid < 0 {
                let s0 = at + 1 + byte(at)
                let len = (byte(s0 + 1) & 0x0f) << 8 | byte(s0 + 2)
                let info = (byte(s0 + 10) & 0x0f) << 8 | byte(s0 + 11)
                var e = s0 + 12 + info
                let end = s0 + 3 + len - 4
                while e + 5 <= end {
                    let type = byte(e)
                    let epid = (byte(e + 1) & 0x1f) << 8 | byte(e + 2)
                    let esLen = (byte(e + 3) & 0x0f) << 8 | byte(e + 4)
                    if type == 0x0f { audioPid = epid; isAAC = true; break }
                    if type == 0x03 || type == 0x04 { audioPid = epid; isAAC = false; break }
                    if [0x81, 0x87, 0x82, 0x8a, 0x06, 0x11, 0x1c].contains(type), other.isEmpty { other = String(type, radix: 16) }
                    e += 5 + esLen
                }
            } else if pid == audioPid {
                if pusi {
                    guard byte(at) == 0, byte(at + 1) == 0, byte(at + 2) == 1 else { open = false; continue }
                    let flags = byte(at + 7)
                    let hdr = byte(at + 8)
                    if firstPts == nil, flags & 0x80 != 0, at + 14 <= b.count { firstPts = Bytes.pts(b, at + 9) }
                    at += 9 + hdr
                    open = true
                }
                if open, at < p + 188 { chunks += b[at..<(p + 188)] }
            }
        }
        if audioPid < 0 { throw ContainerError.unsupported(other.isEmpty ? "no audio" : "audio 0x\(other)") }
        return (isAAC ? .adts(chunks) : .mpeg(chunks), firstPts)
    }

    static func open(ranges: HTTPRanges, head: [UInt8]) async throws -> TransportStreamAudio {
        let size = try await ranges.size()
        guard let first = pts(head, last: false) else { throw ContainerError.unsupported("no times") }
        let tail = try await ranges.get(max(0, size - 700_000), size - 1).bytes
        guard let last = pts(tail, last: true), last > first else { throw ContainerError.unsupported("no times") }
        return TransportStreamAudio(ranges: ranges, duration: last - first, size: size, first: first)
    }

    func read(t0: Double, seconds: Double) async throws -> AudioChunk? {
        let rate = Double(size) / duration
        let secs = min(seconds, (Double(ContainerSniffer.budget) / rate).rounded(.down))
        if secs < 40 { return nil }
        let from = Int64(rate * t0 / 188) * 188
        let to = min(size - 1, from + Int64((rate * secs / 188).rounded(.up)) * 188 + 187)
        let b = try await ranges.get(from, to).bytes
        let d = try Self.demux(b)
        guard let at = d.firstPts ?? Self.pts(b, last: false) else { return nil }
        return AudioChunk(audio: d.audio, startTime: at - first)
    }
}
