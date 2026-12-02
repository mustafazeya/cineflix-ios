import Foundation

/// Byte range requests to one address, with the headers the page used (Referer, User-Agent, cookies).
nonisolated struct HTTPRanges: Sendable {
    let url: URL
    var headers: [String: String] = [:]
    /// Counts the bytes fetched, for tests.
    var counter = ByteCounter()

    final class ByteCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var n: Int64 = 0
        var total: Int64 { lock.withLock { n } }
        func add(_ k: Int) { lock.withLock { n += Int64(k) } }
    }

    private struct Refused: Error {}

    /// The bytes `from...to` (inclusive) and the size of the whole file (0 when the server does not say). A server that answers a range
    /// request with the whole file is turned down.
    func get(_ from: Int64, _ to: Int64) async throws -> (bytes: [UInt8], total: Int64) {
        var req = URLRequest(url: url, timeoutInterval: 30)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 206 else { throw Refused() }
        counter.add(data.count)
        var total: Int64 = 0
        if let range = http.value(forHTTPHeaderField: "Content-Range"), let slash = range.lastIndex(of: "/") {
            total = Int64(range[range.index(after: slash)...].trimmingCharacters(in: .whitespaces)) ?? 0
        }
        return ([UInt8](data), total)
    }

    func size() async throws -> Int64 {
        let r = try await get(0, 0)
        guard r.total > 0 else { throw Refused() }
        return r.total
    }
}

/// What a container reader hands over: the audio of a stretch of the video as a stream AudioToolbox can decode.
nonisolated enum Elementary: Sendable {
    /// AAC frames each with an ADTS header.
    case adts([UInt8])
    /// MPEG audio frames (MP3, MP2).
    case mpeg([UInt8])
    /// A whole FLAC stream (the "fLaC" marker, the metadata blocks, then the frames).
    case flac([UInt8])
    /// Opus packets, with the channel count from the stream's header.
    case opus(channels: Int, packets: [[UInt8]])
}

nonisolated struct AudioChunk: Sendable {
    var audio: Elementary
    /// Where the first sample is on the video's clock.
    var startTime: Double
}

nonisolated enum ContainerError: Error {
    /// The audio cannot be decoded here (AC-3, DTS, Vorbis ...) or the file has no usable index.
    case unsupported(String)
}

/// A video file whose sound is read by picking the bytes of a stretch out of it (js/mediaaudio.js in the TV app does the same).
nonisolated protocol ContainerAudio: Sendable {
    /// Length of the video in seconds.
    var duration: Double { get }
    /// The sound from `t0` for about `seconds`, or nil when that cannot be had within the byte budget.
    func read(t0: Double, seconds: Double) async throws -> AudioChunk?
}

/// Which way a file is read, from its first bytes (never from its name).
nonisolated enum ContainerSniffer {
    /// Most bytes fetched for one window of a file that mixes picture and sound.
    static let budget = 28 * 1024 * 1024
    static let headSize = 262_144

    enum Kind: Equatable {
        /// MP4 family: AVFoundation with the file's index (`MP4Layout`).
        case mp4
        case matroska, transportStream, flv, avi
        /// A playlist: not read, the player is listened to instead.
        case playlist
        /// WMV and the like: cannot be read.
        case unsupported
        /// Anything else (MP3, M4A, AC-3 ...): let AVFoundation try.
        case other
    }

    static func kind(of b: [UInt8]) -> Kind {
        guard b.count >= 12 else { return .other }
        let sig = String(decoding: b[0..<4], as: UTF8.self)
        let second = String(decoding: b[4..<8], as: UTF8.self)
        if ["ftyp", "moov", "mdat", "free", "wide", "skip"].contains(second) { return .mp4 }
        if b[0] == 0x1A, b[1] == 0x45, b[2] == 0xDF, b[3] == 0xA3 { return .matroska }
        if b.count > 376, b[0] == 0x47, b[188] == 0x47, b[376] == 0x47 { return .transportStream }
        if sig == "#EXT" { return .playlist }
        if sig.hasPrefix("FLV") { return .flv }
        if sig == "RIFF", String(decoding: b[8..<12], as: UTF8.self) == "AVI " { return .avi }
        if b[0] == 0x30, b[1] == 0x26, b[2] == 0xB2, b[3] == 0x75 { return .unsupported }
        return .other
    }

    static func open(_ kind: Kind, ranges: HTTPRanges, head: [UInt8]) async throws -> ContainerAudio {
        switch kind {
        case .matroska: return try await MatroskaAudio.open(ranges: ranges, head: head)
        case .transportStream: return try await TransportStreamAudio.open(ranges: ranges, head: head)
        case .flv: return try await FLVAudio.open(ranges: ranges, head: head)
        case .avi: return try await AVIAudio.open(ranges: ranges, head: head)
        default: throw ContainerError.unsupported("not a container this reader handles")
        }
    }
}

// MARK: - Byte helpers

nonisolated enum Bytes {
    static func u32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | UInt32(b[o + 3])
    }

    static func u16le(_ b: [UInt8], _ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }

    static func u32le(_ b: [UInt8], _ o: Int) -> Int {
        Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24
    }

    static func ascii(_ b: [UInt8], _ from: Int, _ to: Int) -> String {
        guard from < b.count else { return "" }
        return String(decoding: b[from..<min(to, b.count)], as: UTF8.self)
    }

    /// 33-bit time stamp in 90 kHz ticks from the 5 bytes of a PES header (seconds).
    static func pts(_ b: [UInt8], _ o: Int) -> Double {
        let v = Double(b[o] & 0x0e) * 536870912 + Double(b[o + 1]) * 4194304 + Double(b[o + 2] & 0xfe) * 16384 + Double(b[o + 3]) * 128 + Double(b[o + 4] >> 1)
        return v / 90000
    }
}

/// What an ADTS header needs, from an AAC AudioSpecificConfig (HE-AAC is described by its AAC-LC core).
nonisolated struct AACConfig {
    var objectType: Int
    var freqIndex: Int
    var channelConfig: Int

    init?(asc: [UInt8]) {
        guard asc.count >= 2 else { return nil }
        var type = Int(asc[0] >> 3)
        if type == 5 || type == 29 { type = 2 }
        guard type >= 1, type <= 4 else { return nil }
        objectType = type
        freqIndex = Int(asc[0] & 7) << 1 | Int(asc[1] >> 7)
        let ch = Int(asc[1] >> 3) & 15
        channelConfig = ch == 0 ? 2 : ch
    }

    /// The 7 byte header for a frame of `size` bytes.
    func adts(_ size: Int) -> [UInt8] {
        let len = size + 7
        return [0xff, 0xf1,
                UInt8(((objectType - 1) << 6) | (freqIndex << 2) | (channelConfig >> 2)),
                UInt8(((channelConfig & 3) << 6) | (len >> 11)),
                UInt8((len >> 3) & 0xff),
                UInt8(((len & 7) << 5) | 0x1f),
                0xfc]
    }
}
