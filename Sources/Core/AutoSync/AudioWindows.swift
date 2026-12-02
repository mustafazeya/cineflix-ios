import Foundation
@preconcurrency import Dispatch
@preconcurrency import AVFoundation
import CoreMedia

/// Where the video's sound can be read from without playing it: an address and the headers the page used for it.
nonisolated struct AudioSource: Equatable, Sendable {
    var url: URL
    var headers: [String: String] = [:]

    var key: String { url.absoluteString }
}

// MARK: - Speech band loudness

/// One second-order filter section (RBJ cookbook, Butterworth Q).
nonisolated struct Biquad {
    private var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    private var z1 = 0.0, z2 = 0.0

    static func lowpass(_ freq: Double, rate: Double) -> Biquad { make(freq, rate, high: false) }
    static func highpass(_ freq: Double, rate: Double) -> Biquad { make(freq, rate, high: true) }

    private static func make(_ freq: Double, _ rate: Double, high: Bool) -> Biquad {
        let w = 2 * Double.pi * min(freq, rate * 0.49) / rate
        let alpha = sin(w) / (2 * 0.7071067811865476)
        let c = cos(w)
        let a0 = 1 + alpha
        var f = Biquad()
        if high {
            f.b0 = (1 + c) / 2 / a0; f.b1 = -(1 + c) / a0; f.b2 = (1 + c) / 2 / a0
        } else {
            f.b0 = (1 - c) / 2 / a0; f.b1 = (1 - c) / a0; f.b2 = (1 - c) / 2 / a0
        }
        f.a1 = -2 * c / a0
        f.a2 = (1 - alpha) / a0
        return f
    }

    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    mutating func reset() { z1 = 0; z2 = 0 }
}

/// Loudness of the speech band (300 to 3400 Hz) per 0.1 s: samples go through a high-pass and a low-pass and the RMS of each 0.1 s is kept.
/// Bins are numbered from sample index 0 (`index / samplesPerBin`). Not thread safe: one thread feeds one meter.
nonisolated final class SpeechBandMeter {
    let rate: Double
    let samplesPerBin: Int
    private var hp: Biquad
    private var lp: Biquad
    private var expected: Int?
    private var index = 0
    private var bin = -1
    private var sumSquares = 0.0
    private var count = 0
    /// Finished bins in order, (bin, RMS on a -1 to 1 scale).
    private(set) var done: [(bin: Int, level: Double)] = []

    init(rate: Double) {
        self.rate = rate
        samplesPerBin = max(1, Int((rate * SubtitleAlign.bin).rounded()))
        hp = .highpass(300, rate: rate)
        lp = .lowpass(3400, rate: rate)
    }

    /// The next samples start at `index`. A jump (a seek) closes the bin being filled and clears the filters.
    func begin(at start: Int) {
        if let expected, abs(start - expected) <= 2 { index = expected; return }
        close()
        hp.reset(); lp.reset()
        index = start
    }

    @inline(__always)
    func add(_ x: Double) {
        let b = index / samplesPerBin
        if b != bin { close(); bin = b }
        let y = lp.process(hp.process(x))
        sumSquares += y * y
        count += 1
        index += 1
        expected = index
    }

    /// Ends the bin being filled; a bin with under half of its samples (the first one of a start in the middle of it) is dropped.
    func close() {
        if bin >= 0, count * 2 >= samplesPerBin { done.append((bin, (sumSquares / Double(count)).squareRoot())) }
        bin = -1; sumSquares = 0; count = 0
    }

    func takeDone() -> [(bin: Int, level: Double)] {
        let out = done
        done.removeAll(keepingCapacity: true)
        return out
    }
}

// MARK: - Reading a file

/// Reads the speech levels of a media address without playing it: three windows of 100 seconds, at 12%, 40% and 68% of the video (the
/// first not before 1 minute), decoded by iOS itself and measured in the speech band. Only the bytes of those stretches (and the file's
/// header) are fetched, by range requests carrying the page's Referer, User-Agent and cookies.
/// Works for MP4/MOV (AAC, MP3, AC-3 ... whatever AVFoundation decodes), Matroska/WebM (AAC, MP3, Opus, FLAC), MPEG-TS, FLV and AVI
/// (AAC, MP3). HLS playlists, WMV, Vorbis, DTS and the like give nil and the player is listened to instead.
nonisolated enum AudioWindows {
    static let sampleRate = 16000.0
    static let minDuration = 600.0
    /// Longest a window may take to read before it is given up.
    static let windowTimeout = 60.0

    /// Three windows (at least two have to come out), or nil when the sound cannot be read this way. The way is chosen by the file's first
    /// bytes: MP4 family and anything unknown go to AVFoundation, Matroska/WebM, MPEG-TS, FLV and AVI to their own readers, playlists
    /// (HLS), WMV and encrypted or undecodable audio give nil. `bytes` counts what was fetched (for tests).
    static func read(_ source: AudioSource, bytes: HTTPRanges.ByteCounter? = nil) async -> [SpeechWindow]? {
        if source.url.isFileURL { return await readWithAVFoundation(source) }
        if source.url.pathExtension.lowercased() == "m3u8" { return nil }
        var ranges = HTTPRanges(url: source.url, headers: source.headers)
        if let bytes { ranges.counter = bytes }
        guard let head = try? await ranges.get(0, Int64(ContainerSniffer.headSize) - 1).bytes else { return nil }
        let kind = ContainerSniffer.kind(of: head)
        switch kind {
        case .playlist, .unsupported:
            return nil
        case .mp4, .other:
            return await readWithAVFoundation(source)
        case .matroska, .transportStream, .flv, .avi:
            guard let audio = try? await ContainerSniffer.open(kind, ranges: ranges, head: head) else { return nil }
            return await windows(duration: audio.duration) { start in
                guard let chunk = try? await audio.read(t0: start, seconds: SubtitleAlign.fileWindow),
                      let levels = AudioDecode.levels(of: chunk.audio) else { return nil }
                return (chunk.startTime, levels)
            }
        }
    }

    /// The three stretches (at 12%, 40% and 68% of the video, the first not before 1 minute) read one after the other.
    private static func windows(duration: Double, _ levels: (Double) async -> (t0: Double, levels: [Double])?) async -> [SpeechWindow]? {
        guard duration.isFinite, duration >= minDuration else { return nil }
        var out: [SpeechWindow] = []
        for start in [max(60, duration * 0.12), duration * 0.4, duration * 0.68] {
            if Task.isCancelled { return nil }
            guard let got = await levels(start), let sp = SubtitleAlign.speechOf(got.levels) else { continue }
            out.append(SpeechWindow(sp: sp, t0: got.t0))
        }
        return out.count >= 2 ? out : nil
    }

    private static func readWithAVFoundation(_ source: AudioSource) async -> [SpeechWindow]? {
        // AVAssetReader refuses an http address, so the bytes come through a resource loader that asks the server for byte ranges.
        let loader = source.url.isFileURL ? nil : RangeAssetLoader(url: source.url, headers: source.headers)
        defer { loader?.cancelAll() }
        let asset = loader?.makeAsset() ?? AVURLAsset(url: source.url)
        guard let duration = try? await asset.load(.duration).seconds,
              (try? await asset.load(.isReadable)) == true,
              let track = (try? await asset.loadTracks(withMediaType: .audio))?.first else { return nil }
        return await windows(duration: duration) { start in
            await levels(asset: asset, track: track, start: start, length: SubtitleAlign.fileWindow)
        }
    }

    /// Cancels a blocked read from another thread.
    private final class ReadJob: @unchecked Sendable {
        private let lock = NSLock()
        private var reader: AVAssetReader?
        private var cancelled = false

        func set(_ r: AVAssetReader) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if cancelled { return false }
            reader = r
            return true
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let r = reader
            lock.unlock()
            r?.cancelReading()
        }

        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    }

    /// Levels (RMS per 0.1 s, NaN where there is no sound) from `start` for `length` seconds, and the time the first of them is at.
    static func levels(asset: AVURLAsset, track: AVAssetTrack, start: Double, length: Double) async -> (t0: Double, levels: [Double])? {
        let job = ReadJob()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<(t0: Double, levels: [Double])?, Never>) in
                let watchdog = DispatchWorkItem { job.cancel() }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + windowTimeout, execute: watchdog)
                DispatchQueue.global(qos: .utility).async {
                    let result = decode(asset: asset, track: track, start: start, length: length, job: job)
                    watchdog.cancel()
                    cont.resume(returning: result)
                }
            }
        } onCancel: { job.cancel() }
    }

    private static func decode(asset: AVURLAsset, track: AVAssetTrack, start: Double, length: Double, job: ReadJob) -> (t0: Double, levels: [Double])? {
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), duration: CMTime(seconds: length, preferredTimescale: 600))
        guard job.set(reader), reader.startReading() else { return nil }

        let meter = SpeechBandMeter(rate: sampleRate)
        var t0: Double?
        var scratch = [Int16](repeating: 0, count: 16384)
        while !job.isCancelled, let buffer = output.copyNextSampleBuffer() {
            guard CMSampleBufferIsValid(buffer), let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
            let frames = CMSampleBufferGetNumSamples(buffer)
            guard pts.isFinite, frames > 0 else { continue }
            if t0 == nil { t0 = pts }
            if scratch.count < frames { scratch = [Int16](repeating: 0, count: frames) }
            let status = scratch.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: min(frames * 2, CMBlockBufferGetDataLength(block)), destination: $0.baseAddress!) }
            guard status == kCMBlockBufferNoErr else { continue }
            meter.begin(at: Int(((pts - t0!) * sampleRate).rounded()))
            for i in 0..<frames { meter.add(Double(scratch[i]) / 32768) }
        }
        meter.close()
        guard reader.status != .failed, !job.isCancelled, let t0 else { return nil }
        let bins = meter.takeDone()
        guard let last = bins.last?.bin, last >= 0 else { return nil }
        var levels = [Double](repeating: .nan, count: last + 1)
        for b in bins { levels[b.bin] = b.level }
        return (t0, levels)
    }
}
