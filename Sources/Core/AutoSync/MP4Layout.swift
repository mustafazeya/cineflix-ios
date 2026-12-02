import Foundation

/// Where the sound of an MP4 or MOV file lies, read from the file's own index: the media data boxes and the byte ranges of the audio chunks
/// in them. With it only the audio bytes are fetched from a server (a video of 5 Mbit/s carries about 200 kbit/s of sound).
nonisolated struct MP4Layout: Sendable {
    struct Span: Sendable {
        var offset: Int64
        var length: Int64
        var end: Int64 { offset + length }
    }

    /// The payload of each `mdat` box (its header is not included).
    var mdat: [Span] = []
    /// The audio track's chunks in file order, near ones joined.
    var audio: [Span] = []

    /// The first audio span that ends after `pos`.
    func audio(after pos: Int64) -> Span? {
        var lo = 0, hi = audio.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if audio[mid].end > pos { hi = mid } else { lo = mid + 1 }
        }
        return lo < audio.count ? audio[lo] : nil
    }

    /// Reads the layout through `fetch(offset, length)`. Nil when the file is not a plain MP4 or MOV with an audio track (a fragmented file,
    /// or no index), in which case the whole file has to be treated as it comes.
    static func read(size: Int64, fetch: (Int64, Int64) async throws -> Data) async -> MP4Layout? {
        var layout = MP4Layout()
        var moov: Span?
        var pos: Int64 = 0
        var boxes = 0
        do {
            while pos + 8 <= size {
                boxes += 1
                if boxes > 64 { return nil }
                let head = [UInt8](try await fetch(pos, min(16, size - pos)))
                guard head.count >= 8 else { return nil }
                var length = Int64(be32(head, 0))
                let type = fourCC(head, 4)
                var header: Int64 = 8
                if length == 1 {
                    guard head.count >= 16 else { return nil }
                    length = Int64(bitPattern: be64(head, 8))
                    header = 16
                } else if length == 0 {
                    length = size - pos
                }
                guard length >= 8, pos + length <= size else { return nil }
                switch type {
                case "moov": moov = Span(offset: pos, length: length)
                case "mdat": layout.mdat.append(Span(offset: pos + header, length: length - header))
                case "moof": return nil
                default: break
                }
                pos += length
            }
            guard let moov, !layout.mdat.isEmpty, moov.length <= 64 << 20 else { return nil }
            let bytes = [UInt8](try await fetch(moov.offset, moov.length))
            guard bytes.count == Int(moov.length) else { return nil }
            layout.audio = audioChunks(in: bytes)
            return layout.audio.isEmpty ? nil : layout
        } catch {
            return nil
        }
    }

    // MARK: Boxes

    private static func be32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }

    private static func be64(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(be32(b, i)) << 32 | UInt64(be32(b, i + 4)) }

    private static func fourCC(_ b: [UInt8], _ i: Int) -> String {
        String(decoding: b[i..<i + 4], as: UTF8.self)
    }

    /// The boxes inside `range` of `b` as (type, payload range).
    private static func children(_ b: [UInt8], _ range: Range<Int>) -> [(type: String, body: Range<Int>)] {
        var out: [(String, Range<Int>)] = []
        var i = range.lowerBound
        while i + 8 <= range.upperBound {
            var length = Int(be32(b, i))
            var header = 8
            if length == 1 {
                guard i + 16 <= range.upperBound else { break }
                length = Int(truncatingIfNeeded: be64(b, i + 8))
                header = 16
            } else if length == 0 {
                length = range.upperBound - i
            }
            guard length >= header, i + length <= range.upperBound else { break }
            out.append((fourCC(b, i + 4), i + header..<i + length))
            i += length
        }
        return out
    }

    private static func child(_ b: [UInt8], _ range: Range<Int>, _ type: String) -> Range<Int>? {
        children(b, range).first { $0.type == type }?.body
    }

    /// The chunks of the first audio track in a `moov` box (the whole box, header included).
    private static func audioChunks(in b: [UInt8]) -> [Span] {
        guard b.count > 8 else { return [] }
        for trak in children(b, 8..<b.count) where trak.type == "trak" {
            guard let mdia = child(b, trak.body, "mdia"), let hdlr = child(b, mdia, "hdlr"), hdlr.count >= 12,
                  fourCC(b, hdlr.lowerBound + 8) == "soun",
                  let minf = child(b, mdia, "minf"), let stbl = child(b, minf, "stbl") else { continue }
            return chunkSpans(b, stbl)
        }
        return []
    }

    private static let joinGap: Int64 = 32 << 10

    private static func chunkSpans(_ b: [UInt8], _ stbl: Range<Int>) -> [Span] {
        guard let stsz = child(b, stbl, "stsz"), stsz.count >= 12,
              let stsc = child(b, stbl, "stsc"), stsc.count >= 8 else { return [] }
        var offsets: [Int64] = []
        if let stco = child(b, stbl, "stco"), stco.count >= 8 {
            let n = Int(be32(b, stco.lowerBound + 4))
            guard stco.count >= 8 + n * 4 else { return [] }
            for k in 0..<n { offsets.append(Int64(be32(b, stco.lowerBound + 8 + k * 4))) }
        } else if let co64 = child(b, stbl, "co64"), co64.count >= 8 {
            let n = Int(be32(b, co64.lowerBound + 4))
            guard co64.count >= 8 + n * 8 else { return [] }
            for k in 0..<n { offsets.append(Int64(truncatingIfNeeded: be64(b, co64.lowerBound + 8 + k * 8))) }
        } else {
            return []
        }
        let fixed = Int(be32(b, stsz.lowerBound + 4))
        let samples = Int(be32(b, stsz.lowerBound + 8))
        guard fixed != 0 || stsz.count >= 12 + samples * 4 else { return [] }
        let runs = Int(be32(b, stsc.lowerBound + 4))
        guard runs > 0, stsc.count >= 8 + runs * 12 else { return [] }
        var firstChunk: [Int] = [], perChunk: [Int] = []
        for k in 0..<runs {
            firstChunk.append(Int(be32(b, stsc.lowerBound + 8 + k * 12)))
            perChunk.append(Int(be32(b, stsc.lowerBound + 12 + k * 12)))
        }
        var spans: [Span] = []
        var sample = 0
        var run = 0
        for chunk in 0..<offsets.count {
            while run + 1 < runs, firstChunk[run + 1] <= chunk + 1 { run += 1 }
            var length: Int64 = 0
            for _ in 0..<perChunk[run] {
                guard sample < samples else { break }
                length += fixed != 0 ? Int64(fixed) : Int64(be32(b, stsz.lowerBound + 12 + sample * 4))
                sample += 1
            }
            guard length > 0 else { continue }
            // Chunks a few kilobytes apart are fetched as one: a request costs more than the bytes between them.
            if let last = spans.last, offsets[chunk] >= last.end, offsets[chunk] - last.end <= joinGap {
                spans[spans.count - 1].length = offsets[chunk] + length - last.offset
            } else {
                spans.append(Span(offset: offsets[chunk], length: length))
            }
        }
        return spans.sorted { $0.offset < $1.offset }
    }
}
