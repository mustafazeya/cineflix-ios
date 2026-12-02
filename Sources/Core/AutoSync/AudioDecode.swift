import Foundation
import AudioToolbox

/// Decodes the audio of a container reader with AudioToolbox, in memory, to 16 kHz mono and measures the speech band per 0.1 s.
/// AAC, MPEG audio and FLAC are read as files of their own kind; Opus is wrapped in a CAF file. Nothing is written to disk.
nonisolated enum AudioDecode {
    static let rate = 16000.0

    /// RMS of the speech band (300 to 3400 Hz) per 0.1 s from the first sample, or nil when it cannot be decoded.
    static func levels(of audio: Elementary) -> [Double]? {
        let bytes: [UInt8]
        let hint: AudioFileTypeID
        switch audio {
        case .adts(let b): bytes = b; hint = kAudioFileAAC_ADTSType
        case .mpeg(let b): bytes = b; hint = kAudioFileMP3Type
        case .flac(let b): bytes = b; hint = kAudioFileFLACType
        case .opus(let channels, let packets):
            guard let caf = opusCAF(channels: channels, packets: packets) else { return nil }
            bytes = caf; hint = kAudioFileCAFType
        }
        guard let pcm = decode(bytes, hint: hint), pcm.count >= Int(rate) else { return nil }
        let meter = SpeechBandMeter(rate: rate)
        meter.begin(at: 0)
        for s in pcm { meter.add(Double(s) / 32768) }
        meter.close()
        let bins = meter.takeDone()
        guard let last = bins.last?.bin else { return nil }
        var levels = [Double](repeating: .nan, count: last + 1)
        for b in bins { levels[b.bin] = b.level }
        return levels
    }

    /// 16 kHz mono 16 bit samples.
    static func decode(_ bytes: [UInt8], hint: AudioFileTypeID) -> [Int16]? {
        let source = DecodeSource(bytes)
        var file: AudioFileID?
        let opened = AudioFileOpenWithCallbacks(Unmanaged.passUnretained(source).toOpaque(), audioReadProc, nil, audioSizeProc, nil, hint, &file)
        guard opened == noErr, let file else { return nil }
        defer { AudioFileClose(file) }
        var ext: ExtAudioFileRef?
        guard ExtAudioFileWrapAudioFileID(file, false, &ext) == noErr, let ext else { return nil }
        defer { ExtAudioFileDispose(ext) }
        var client = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                                                 mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                                                 mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
                                                 mBitsPerChannel: 16, mReserved: 0)
        guard ExtAudioFileSetProperty(ext, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout.size(ofValue: client)), &client) == noErr else { return nil }
        var out: [Int16] = []
        var buffer = [Int16](repeating: 0, count: 16384)
        while true {
            var frames = UInt32(buffer.count)
            let status = buffer.withUnsafeMutableBytes { raw -> OSStatus in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                return ExtAudioFileRead(ext, &frames, &list)
            }
            if status != noErr || frames == 0 { break }
            out += buffer[0..<Int(frames)]
        }
        return out.isEmpty ? nil : out
    }

    // MARK: Opus in CAF

    /// Samples (at 48 kHz) in an Opus packet, from its table-of-contents byte; nil for a malformed packet.
    static func opusFrames(_ p: [UInt8]) -> Int? {
        guard let toc = p.first else { return nil }
        let config = Int(toc >> 3)
        let ms10: Int  // frame length in units of 2.5 ms
        switch config {
        case 0...11: ms10 = [4, 8, 16, 24][config % 4]
        case 12...15: ms10 = [4, 8][config % 2]
        default: ms10 = [1, 2, 4, 8][config % 4]
        }
        let count: Int
        switch toc & 3 {
        case 0: count = 1
        case 1, 2: count = 2
        default:
            guard p.count >= 2 else { return nil }
            count = Int(p[1] & 0x3f)
        }
        return count * ms10 * 120
    }

    private static func be<T: FixedWidthInteger>(_ v: T) -> [UInt8] {
        withUnsafeBytes(of: v.bigEndian) { Array($0) }
    }

    private static func vlq(_ n: Int) -> [UInt8] {
        var parts: [UInt8] = [UInt8(n & 0x7f)]
        var v = n >> 7
        while v > 0 { parts.insert(UInt8(v & 0x7f) | 0x80, at: 0); v >>= 7 }
        return parts
    }

    /// A CAF file of Opus packets the way Apple writes them: audio description, magic cookie, channel layout, packet table and data.
    /// Every packet has to be of the same length (20 ms in practice), otherwise nil.
    static func opusCAF(channels: Int, packets: [[UInt8]]) -> [UInt8]? {
        let frames = packets.map { opusFrames($0) }
        guard let per = frames.first ?? nil, !frames.contains(where: { $0 != per }) else { return nil }
        let ch = max(1, min(channels, 2))
        var out = Array("caff".utf8) + be(UInt16(1)) + be(UInt16(0))
        out += Array("desc".utf8) + be(Int64(32))
        out += be(Double(48000).bitPattern) + Array("opus".utf8) + be(UInt32(0)) + be(UInt32(0)) + be(UInt32(per)) + be(UInt32(ch)) + be(UInt32(0))
        out += Array("kuki".utf8) + be(Int64(28))
        out += be(UInt32(0x800)) + be(UInt32(48000)) + be(UInt32(per)) + be(UInt32(bitPattern: -1000)) + be(UInt32(ch)) + be(UInt32(0)) + be(UInt32(0))
        out += Array("chan".utf8) + be(Int64(12)) + be(UInt32(ch == 1 ? (100 << 16 | 1) : (101 << 16 | 2))) + be(UInt32(0)) + be(UInt32(0))
        var table: [UInt8] = []
        for p in packets { table += vlq(p.count) }
        let pakt = be(Int64(packets.count)) + be(Int64(packets.count * per)) + be(Int32(0)) + be(Int32(0)) + table
        out += Array("pakt".utf8) + be(Int64(pakt.count)) + pakt
        let size = packets.reduce(0) { $0 + $1.count }
        out += Array("data".utf8) + be(Int64(size + 4)) + be(UInt32(0))
        for p in packets { out += p }
        return out
    }
}

private nonisolated final class DecodeSource {
    let bytes: [UInt8]
    init(_ b: [UInt8]) { bytes = b }
}

private nonisolated func audioReadProc(_ client: UnsafeMutableRawPointer, _ position: Int64, _ count: UInt32, _ buffer: UnsafeMutableRawPointer, _ actual: UnsafeMutablePointer<UInt32>) -> OSStatus {
    let source = Unmanaged<DecodeSource>.fromOpaque(client).takeUnretainedValue()
    let start = Int(position)
    guard start >= 0, start <= source.bytes.count else { actual.pointee = 0; return kAudioFileUnspecifiedError }
    let n = min(Int(count), source.bytes.count - start)
    if n > 0 { source.bytes.withUnsafeBytes { raw in buffer.copyMemory(from: raw.baseAddress! + start, byteCount: n) } }
    actual.pointee = UInt32(n)
    return noErr
}

private nonisolated func audioSizeProc(_ client: UnsafeMutableRawPointer) -> Int64 {
    Int64(Unmanaged<DecodeSource>.fromOpaque(client).takeUnretainedValue().bytes.count)
}
