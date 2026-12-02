import Foundation
import AVFoundation

/// Keeps the subtitle lined up with the video's own sound, and tells which of several files fits the video.
///
/// The sound is read in two ways. For an address iOS can open as a file the speech levels of three stretches of the video are read without
/// playing it (`AudioWindows`). Where that is not possible (HLS and other streams) the app's own player is listened to while it plays
/// (`SpeechTap`) and one window is matched. Nothing is recorded or sent anywhere, the viewer's sound is untouched, and a delay the viewer set
/// by hand is never changed.
final class SubtitleAutoSync {
    enum WindowsResult {
        case unavailable
        case pending
        case ready([SpeechWindow])
    }

    /// A subtitle file is being chosen (the sheet or the automatic start): only one chooser runs at a time.
    var choosing = false
    private var controller: SubtitleController?
    private var video: VideoControl?
    private var duration: () -> Double = { 0 }
    /// Called after the speed or delay was changed here, so the screen can save it.
    var onAligned: (() -> Void)?

    private var source: AudioSource?
    private var canListen = false
    private var reads: [String: Task<[SpeechWindow]?, Never>] = [:]
    private var job: Task<Void, Never>?
    private var epoch = 0
    private var tap: SpeechTap?
    private weak var tapItem: AVPlayerItem?

    func bind(controller: SubtitleController, video: VideoControl, duration: @escaping () -> Double) {
        guard self.controller !== controller else { return }
        self.controller = controller
        self.video = video
        self.duration = duration
        restart()
    }

    /// The address the video's sound can be read from (nil when not known) and whether the app's own player is playing it.
    func setSource(_ source: AudioSource?, canListen: Bool) {
        guard source != self.source || canListen != self.canListen else { return }
        self.source = source
        self.canListen = canListen
        restart()
    }

    /// The subtitle file changed (loaded, picked by hand, cleared).
    func subtitleChanged() { restart() }

    /// A new video: forget everything read so far.
    func reset() {
        job?.cancel(); job = nil
        epoch += 1
        for t in reads.values { t.cancel() }
        reads = [:]
        source = nil
        canListen = false
        releaseTap()
    }

    func stop() {
        reset()
        controller = nil
    }

    // MARK: Windows from the file

    private func read(_ source: AudioSource) -> Task<[SpeechWindow]?, Never> {
        if let t = reads[source.key] { return t }
        let t = Task.detached(priority: .utility) { await AudioWindows.read(source) }
        reads[source.key] = t
        return t
    }

    /// The speech windows of the video for the address known now, read once per address. Waits at most `limit` seconds for a slow read, which
    /// carries on in the background.
    func windows(limit: Double = 40) async -> WindowsResult {
        guard let source else { return .unavailable }
        let task = read(source)
        return await withCheckedContinuation { (cont: CheckedContinuation<WindowsResult, Never>) in
            var answered = false
            Task {
                let r = await task.value
                if !answered { answered = true; cont.resume(returning: r.map { .ready($0) } ?? .unavailable) }
            }
            Task {
                try? await Task.sleep(for: .seconds(limit))
                if !answered { answered = true; cont.resume(returning: .pending) }
            }
        }
    }

    /// Video length over the last line, the speed a file of another frame rate needs, when it is about 1 to 10% off.
    func extraRatio(for cues: [SubtitleCue]) -> Double? {
        let d = duration()
        guard d > 0, let last = cues.last?.end, last > 0 else { return nil }
        return d / last
    }

    // MARK: Following the current subtitle

    private func restart() {
        job?.cancel(); job = nil
        epoch += 1
        guard let controller, controller.isOn, !controller.manual else { releaseTap(); return }
        let mine = epoch
        job = Task { await run(mine) }
    }

    private func current(_ mine: Int) -> Bool {
        guard let controller else { return false }
        return mine == epoch && !Task.isCancelled && controller.isOn && !controller.manual
    }

    private func run(_ mine: Int) async {
        guard current(mine) else { return }
        if let source {
            let wins = await read(source).value
            guard current(mine) else { return }
            if let wins {
                releaseTap()
                if let res = await solve(wins), current(mine) { apply(res) }
                return
            }
        }
        if canListen { await listen(mine) } else { releaseTap() }
    }

    private func solve(_ wins: [SpeechWindow]) async -> AlignResult? {
        guard let controller else { return nil }
        let base = controller.baseCues
        let extra = extraRatio(for: base)
        return await Task.detached(priority: .utility) { SubtitleAlign.solve(wins, base, extraRatio: extra) }.value
    }

    private func apply(_ res: AlignResult) {
        guard res.ok, let controller else { return }
        if abs(res.offset - controller.offset) >= 0.3 || abs(res.ratio - controller.scale) > 0.0004 {
            controller.align(scale: res.ratio, offset: res.offset)
            onAligned?()
        }
    }

    // MARK: Listening to the player

    private func listen(_ mine: Int) async {
        var listener = SpeechListener()
        var attachTries = 0
        var waited = 0
        while current(mine), !listener.exhausted {
            try? await Task.sleep(for: .milliseconds(500))
            guard current(mine) else { break }
            guard let item = video?.player?.currentItem else {
                waited += 1
                if waited > 40 { break }
                continue
            }
            if tapItem !== item || tap == nil {
                guard item.status == .readyToPlay else { continue }
                releaseTap()
                attachTries += 1
                if let t = await SpeechTap.attach(to: item) {
                    tap = t
                    tapItem = item
                } else if attachTries >= 3 {
                    break
                } else {
                    continue
                }
            }
            guard let tap else { continue }
            for b in tap.drain() {
                guard let window = listener.add(bin: b.bin, level: b.level) else { continue }
                guard let res = await solve([window]), current(mine) else { continue }
                if res.ok {
                    apply(res)
                    releaseTap()
                    return
                }
            }
        }
        // A newer job may already use the tap.
        if mine == epoch { releaseTap() }
    }

    private func releaseTap() {
        if let item = tapItem, tap != nil { SpeechTap.detach(from: item) }
        tap = nil
        tapItem = nil
    }
}
