import Foundation

/// WebM and Matroska: the clusters of a stretch are found through the file's Cues (its time index) and fetched alone, within a byte budget.
/// AAC and MP3 blocks come out as ADTS and raw MPEG audio, Opus as packets and FLAC as a FLAC stream. Vorbis, AC-3, DTS and the rest
/// cannot be decoded on iOS and fail cleanly.
nonisolated final class MatroskaAudio: ContainerAudio, @unchecked Sendable {
    private struct Element {
        var id: Int
        var start: Int
        var body: Int
        var end: Int
        var size: Int
        /// The whole body is inside the bytes looked at.
        var complete: Bool
    }

    private struct Point {
        var t: Double
        var pos: Int64
    }

    private let ranges: HTTPRanges
    let duration: Double
    private let track: Int
    private let codec: String
    private let priv: [UInt8]
    private let scale: Double
    private let points: [Point]

    private init(ranges: HTTPRanges, duration: Double, track: Int, codec: String, priv: [UInt8], scale: Double, points: [Point]) {
        self.ranges = ranges
        self.duration = duration
        self.track = track
        self.codec = codec
        self.priv = priv
        self.scale = scale
        self.points = points
    }

    // MARK: EBML

    private static func vintId(_ b: [UInt8], _ p: Int) -> (id: Int, len: Int)? {
        guard p < b.count else { return nil }
        let first = b[p]
        var len = 1
        while len <= 4, first & (0x80 >> UInt8(len - 1)) == 0 { len += 1 }
        guard len <= 4, p + len <= b.count else { return nil }
        var id = 0
        for i in 0..<len { id = id * 256 + Int(b[p + i]) }
        return (id, len)
    }

    private static func vintSize(_ b: [UInt8], _ p: Int) -> (size: Int, len: Int)? {
        guard p < b.count else { return nil }
        let first = b[p]
        var len = 1
        while len <= 8, first & (0x80 >> UInt8(len - 1)) == 0 { len += 1 }
        guard len <= 8, p + len <= b.count else { return nil }
        let mask = UInt8(0xff >> len)
        var v = Int(first & mask)
        var allOnes = first & mask == mask
        for i in 1..<max(len, 1) { v = v * 256 + Int(b[p + i]); if b[p + i] != 0xff { allOnes = false } }
        return (allOnes ? -1 : v, len)
    }

    private static func elements(_ b: [UInt8], _ from: Int, _ to: Int) -> [Element] {
        var out: [Element] = []
        var p = from
        let limit = min(to, b.count)
        while p + 2 <= limit {
            guard let id = vintId(b, p), let sz = vintSize(b, p + id.len) else { break }
            let body = p + id.len + sz.len
            let end = sz.size < 0 ? limit : min(limit, body + sz.size)
            out.append(Element(id: id.id, start: p, body: body, end: end, size: sz.size, complete: sz.size >= 0 && body + sz.size <= limit))
            if sz.size < 0 { break }
            p = end
        }
        return out
    }

    private static func uint(_ b: [UInt8], _ from: Int, _ to: Int) -> Int {
        var v = 0
        for i in from..<min(to, from + 8) { v = v &* 256 &+ Int(b[i]) }
        return v
    }

    private static func float(_ b: [UInt8], _ from: Int, _ to: Int) -> Double {
        if to - from == 8 { return Double(bitPattern: UInt64(truncatingIfNeeded: uint(b, from, to))) }
        if to - from == 4 { return Double(Float(bitPattern: UInt32(truncatingIfNeeded: uint(b, from, to)))) }
        return 0
    }

    private static let supported: Set<String> = ["A_AAC", "A_MPEG", "A_OPUS", "A_FLAC"]

    // MARK: Opening

    static func open(ranges: HTTPRanges, head: [UInt8]) async throws -> MatroskaAudio {
        let top = elements(head, 0, head.count)
        guard let seg = top.first(where: { $0.id == 0x18538067 }) else { throw ContainerError.unsupported("no segment") }
        let kids = elements(head, seg.body, head.count)
        guard let info = kids.first(where: { $0.id == 0x1549A966 }), let tracks = kids.first(where: { $0.id == 0x1654AE6B }),
              info.complete, tracks.complete else { throw ContainerError.unsupported("header too large") }
        var scale = 1_000_000.0
        var seconds = 0.0
        for e in elements(head, info.body, info.end) {
            if e.id == 0x2AD7B1 { scale = Double(uint(head, e.body, e.end)) }
            if e.id == 0x4489 { seconds = float(head, e.body, e.end) }
        }
        seconds = seconds * scale / 1e9

        var audio: (num: Int, codec: String, priv: [UInt8])?
        for te in elements(head, tracks.body, tracks.end) where te.id == 0xAE && audio == nil {
            var num = 0, type = 0, codec = ""
            var priv: [UInt8] = []
            for e in elements(head, te.body, te.end) {
                switch e.id {
                case 0xD7: num = uint(head, e.body, e.end)
                case 0x83: type = uint(head, e.body, e.end)
                case 0x86: codec = Bytes.ascii(head, e.body, e.end)
                case 0x63A2: priv = Array(head[e.body..<e.end])
                default: break
                }
            }
            if type == 2 { audio = (num, codec, priv) }
        }
        guard let audio else { throw ContainerError.unsupported("no audio") }
        let family = String(audio.codec.split(separator: "/").first ?? "")
        guard supported.contains(family) else { throw ContainerError.unsupported("audio \(audio.codec)") }
        if family == "A_AAC", AACConfig(asc: audio.priv) == nil { throw ContainerError.unsupported("aac without config") }

        // Where the Cues are, from the SeekHead.
        let segStart = Int64(seg.body)
        var cuesPos: Int64 = -1
        if let seek = kids.first(where: { $0.id == 0x114D9B74 }) {
            for e in elements(head, seek.body, seek.end) where e.id == 0x4DBB {
                var id = 0, pos = -1
                for x in elements(head, e.body, e.end) {
                    if x.id == 0x53AB { id = uint(head, x.body, x.end) }
                    if x.id == 0x53AC { pos = uint(head, x.body, x.end) }
                }
                if id == 0x1C53BB6B { cuesPos = Int64(pos) }
            }
        }
        var cueBytes: [UInt8]
        var cueEl: Element
        if let inHead = kids.first(where: { $0.id == 0x1C53BB6B && $0.complete }) {
            cueBytes = head
            cueEl = inHead
        } else if cuesPos >= 0 {
            let h = try await ranges.get(segStart + cuesPos, segStart + cuesPos + 15).bytes
            guard let id = vintId(h, 0), let sz = vintSize(h, id.len), sz.size >= 0 else { throw ContainerError.unsupported("no cues") }
            let total = id.len + sz.len + sz.size
            guard total <= 16 * 1024 * 1024 else { throw ContainerError.unsupported("cues too big") }
            cueBytes = try await ranges.get(segStart + cuesPos, segStart + cuesPos + Int64(total) - 1).bytes
            guard let el = elements(cueBytes, 0, cueBytes.count).first else { throw ContainerError.unsupported("no cues") }
            cueEl = el
        } else {
            throw ContainerError.unsupported("no cues")
        }

        var points: [Point] = []
        for cp in elements(cueBytes, cueEl.body, cueEl.end) where cp.id == 0xBB {
            var time = 0
            var pos: Int64 = -1
            for e in elements(cueBytes, cp.body, cp.end) {
                if e.id == 0xB3 { time = uint(cueBytes, e.body, e.end) }
                if e.id == 0xB7 {
                    var tr = 0
                    var cpos: Int64 = -1
                    for x in elements(cueBytes, e.body, e.end) {
                        if x.id == 0xF7 { tr = uint(cueBytes, x.body, x.end) }
                        if x.id == 0xF1 { cpos = Int64(uint(cueBytes, x.body, x.end)) }
                    }
                    if cpos >= 0, tr == audio.num || pos < 0 { pos = cpos }
                }
            }
            if pos >= 0 { points.append(Point(t: Double(time) * scale / 1e9, pos: segStart + pos)) }
        }
        points.sort { $0.t < $1.t }
        var uniq: [Point] = []
        for p in points where uniq.last?.pos != p.pos { uniq.append(p) }
        guard uniq.count >= 2 else { throw ContainerError.unsupported("few cues") }
        return MatroskaAudio(ranges: ranges, duration: seconds > 0 ? seconds : uniq[uniq.count - 1].t + 5, track: audio.num,
                             codec: family, priv: audio.priv, scale: scale, points: uniq)
    }

    // MARK: Reading

    func read(t0: Double, seconds: Double) async throws -> AudioChunk? {
        let budget = Int64(ContainerSniffer.budget)
        var a = -1
        for i in 0..<points.count where points[i].t <= t0 { a = i }
        if a < 0 { a = 0 }
        var z = a
        while z + 1 < points.count, points[z + 1].t < t0 + seconds, points[z + 1].pos - points[a].pos < budget { z += 1 }
        let from = points[a].pos
        let to = z + 1 < points.count ? points[z + 1].pos : from + budget
        if to - from > budget + 4 * 1024 * 1024 { return nil }
        if points[min(z + 1, points.count - 1)].t - points[a].t < 40 { return nil }
        let data = try await ranges.get(from, to - 1).bytes

        var frames: [[UInt8]] = []
        var first: Double?
        for cl in Self.elements(data, 0, data.count) where cl.id == 0x1F43B675 {
            var base = 0.0
            for e in Self.elements(data, cl.body, cl.end) {
                var block: Element?
                if e.id == 0xE7 { base = Double(Self.uint(data, e.body, e.end)) }
                else if e.id == 0xA3, e.complete { block = e }
                else if e.id == 0xA0 { block = Self.elements(data, e.body, e.end).first { $0.id == 0xA1 && $0.complete } }
                guard let block, let tn = Self.vintSize(data, block.body), block.body + tn.len + 3 <= block.end else { continue }
                let number = tn.size
                let rel = Int(Int16(bitPattern: UInt16(data[block.body + tn.len]) << 8 | UInt16(data[block.body + tn.len + 1])))
                let flags = data[block.body + tn.len + 2]
                guard number == track, flags & 0x06 == 0 else { continue }
                if first == nil { first = (base + Double(rel)) * scale / 1e9 }
                frames.append(Array(data[(block.body + tn.len + 3)..<block.end]))
            }
        }
        guard let first, !frames.isEmpty else { return nil }
        let audio: Elementary
        switch codec {
        case "A_AAC":
            guard let cfg = AACConfig(asc: priv) else { return nil }
            audio = .adts(frames.flatMap { cfg.adts($0.count) + $0 })
        case "A_MPEG":
            audio = .mpeg(frames.flatMap { $0 })
        case "A_FLAC":
            let header = priv.starts(with: Array("fLaC".utf8)) ? priv : Array("fLaC".utf8) + priv
            audio = .flac(header + frames.flatMap { $0 })
        case "A_OPUS":
            audio = .opus(channels: priv.count > 9 ? Int(priv[9]) : 2, packets: frames)
        default:
            return nil
        }
        return AudioChunk(audio: audio, startTime: first)
    }
}
