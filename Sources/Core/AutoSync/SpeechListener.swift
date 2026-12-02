import Foundation

/// Collects speech levels (keyed by the video's own clock) into one window of up to 150 seconds. A window is closed when the viewer seeks.
/// Hands back a window to try whenever it holds 60 seconds, again every 40 seconds more, and when it closes with more than was tried.
nonisolated struct SpeechListener {
    static let maxBins = 1500
    static let firstTry = SubtitleAlign.minBins
    static let retryEvery = 400
    /// Windows closed before listening stops.
    static let maxWindows = 4

    private(set) var first = 0
    private(set) var levels: [Double] = []
    private(set) var closed = 0
    private var tried = 0
    private var nextTry = SpeechListener.firstTry

    var exhausted: Bool { closed >= Self.maxWindows }

    mutating func add(bin: Int, level: Double) -> SpeechWindow? {
        var out: SpeechWindow?
        if !levels.isEmpty {
            let last = first + levels.count - 1
            // A jump back, or a gap of more than 2 seconds, is a seek.
            if bin < last - 5 || bin - last > 20 { out = close() }
        }
        if levels.isEmpty {
            first = bin
            levels = [level]
        } else {
            let last = first + levels.count - 1
            if bin > last {
                levels += [Double](repeating: .nan, count: bin - last - 1)
                levels.append(level)
            } else if bin >= first {
                let i = bin - first
                levels[i] = levels[i].isNaN ? level : max(levels[i], level)
            }
        }
        if out == nil {
            if levels.count >= Self.maxBins {
                out = close()
            } else if levels.count >= nextTry {
                nextTry += Self.retryEvery
                tried = levels.count
                out = window()
            }
        }
        return out
    }

    private func window() -> SpeechWindow? {
        SubtitleAlign.speechOf(levels).map { SpeechWindow(sp: $0, t0: Double(first) * SubtitleAlign.bin) }
    }

    private mutating func close() -> SpeechWindow? {
        let out = levels.count >= Self.firstTry && levels.count > tried ? window() : nil
        levels = []
        tried = 0
        nextTry = Self.firstTry
        closed += 1
        return out
    }
}
