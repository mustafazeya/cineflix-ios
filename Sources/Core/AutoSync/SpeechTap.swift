import Foundation
import AVFoundation
import MediaToolbox

/// Listens to the sound the player itself plays (an audio tap on the playing item) and measures the speech band per 0.1 s, keyed by the
/// item's own media time. The tap passes the sound through untouched and sits before the volume, so what the viewer hears is not changed.
/// It works for anything AVPlayer plays, HLS included, as long as the item has a readable audio track.
nonisolated final class SpeechTap: @unchecked Sendable {
    private let lock = NSLock()
    private var meter: SpeechBandMeter?
    private var format = AudioStreamBasicDescription()
    private var pending: [(bin: Int, level: Double)] = []

    /// Bins measured since the last call, in order. Bin `b` covers media time `b * 0.1` s.
    func drain() -> [(bin: Int, level: Double)] {
        lock.lock(); defer { lock.unlock() }
        let out = pending
        pending.removeAll(keepingCapacity: true)
        return out
    }

    /// Attaches a tap to the item's audio, or returns nil (quietly) when there is no readable audio track or the item is protected.
    @MainActor
    static func attach(to item: AVPlayerItem) async -> SpeechTap? {
        guard item.audioMix == nil, let track = try? await item.asset.loadTracks(withMediaType: .audio).first else { return nil }
        if let protected = try? await item.asset.load(.hasProtectedContent), protected { return nil }
        let me = SpeechTap()
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(me).toOpaque(),
            init: speechTapInit, finalize: speechTapFinalize, prepare: speechTapPrepare, unprepare: speechTapUnprepare, process: speechTapProcess)
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        guard status == noErr, let tap else {
            Unmanaged.passUnretained(me).release()
            return nil
        }
        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        item.audioMix = mix
        return me
    }

    /// Takes the tap off the item again.
    @MainActor
    static func detach(from item: AVPlayerItem) { item.audioMix = nil }

    fileprivate func prepare(_ asbd: AudioStreamBasicDescription) {
        lock.lock(); defer { lock.unlock() }
        format = asbd
        meter = SpeechBandMeter(rate: asbd.mSampleRate)
    }

    fileprivate func unprepare() {
        lock.lock(); defer { lock.unlock() }
        meter?.close()
        if let meter { pending += meter.takeDone() }
        meter = nil
    }

    fileprivate func analyze(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int, start: CMTime) {
        guard frames > 0, start.isNumeric, start.seconds.isFinite else { return }
        lock.lock(); defer { lock.unlock() }
        guard let meter else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        let channels = max(1, Int(format.mChannelsPerFrame))
        guard isFloat || format.mBitsPerChannel == 16, buffers.count > 0 else { return }
        meter.begin(at: Int((start.seconds * format.mSampleRate).rounded()))

        @inline(__always) func sample(_ buffer: AudioBuffer, _ i: Int) -> Double {
            guard let data = buffer.mData else { return 0 }
            return isFloat ? Double(data.assumingMemoryBound(to: Float.self)[i]) : Double(data.assumingMemoryBound(to: Int16.self)[i]) / 32768
        }
        for f in 0..<frames {
            var sum = 0.0
            var n = 0
            if interleaved {
                for c in 0..<channels { sum += sample(buffers[0], f * channels + c); n += 1 }
            } else {
                for b in buffers { sum += sample(b, f); n += 1 }
            }
            meter.add(sum / Double(max(1, n)))
        }
        let finished = meter.takeDone()
        if !finished.isEmpty {
            pending += finished
            // Nobody may be reading: keep the last 200 seconds only.
            if pending.count > 2000 { pending.removeFirst(pending.count - 2000) }
        }
    }
}

private nonisolated func speechTapInit(_ tap: MTAudioProcessingTap, _ clientInfo: UnsafeMutableRawPointer?, _ storage: UnsafeMutablePointer<UnsafeMutableRawPointer?>) {
    storage.pointee = clientInfo
}

private nonisolated func speechTapFinalize(_ tap: MTAudioProcessingTap) {
    Unmanaged<SpeechTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private nonisolated func speechTapPrepare(_ tap: MTAudioProcessingTap, _ maxFrames: CMItemCount, _ format: UnsafePointer<AudioStreamBasicDescription>) {
    Unmanaged<SpeechTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().prepare(format.pointee)
}

private nonisolated func speechTapUnprepare(_ tap: MTAudioProcessingTap) {
    Unmanaged<SpeechTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().unprepare()
}

private nonisolated func speechTapProcess(_ tap: MTAudioProcessingTap, _ frames: CMItemCount, _ flags: MTAudioProcessingTapFlags,
                              _ list: UnsafeMutablePointer<AudioBufferList>, _ framesOut: UnsafeMutablePointer<CMItemCount>,
                              _ flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>) {
    var range = CMTimeRange()
    guard MTAudioProcessingTapGetSourceAudio(tap, frames, list, flagsOut, &range, framesOut) == noErr else { return }
    Unmanaged<SpeechTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().analyze(list, frames: framesOut.pointee, start: range.start)
}
