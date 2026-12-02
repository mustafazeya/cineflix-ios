import Foundation

/// Pure checks that compare a subtitle file with the real length of the video. The TV app implements the same rules in JS.
enum SubtitleSync {
    enum Verdict: Equatable {
        case ok
        case stretch(Double)
        case tooLong(excess: Double)
        case tooShort
    }

    /// Scales tried, in order, when a file outlasts the video: a tiny trim, 25 to 24 fps, and 23.976 to 25 fps.
    static let scales: [Double] = [0.999, 0.96, 0.95904]

    static func verdict(_ cues: [SubtitleCue], duration: Double) -> Verdict {
        guard duration >= 600, let last = cues.map(\.end).max() else { return .ok }
        if last <= duration * 1.003 + 3 {
            return duration >= 1200 && last < 0.45 * duration ? .tooShort : .ok
        }
        for k in scales where last * k <= duration + 3 && last * k >= 0.8 * duration {
            return .stretch(k)
        }
        return .tooLong(excess: last - duration)
    }

    static func applyScale(_ cues: [SubtitleCue], _ k: Double) -> [SubtitleCue] {
        cues.map { SubtitleCue(start: $0.start * k, end: $0.end * k, text: $0.text) }
    }

    /// The offset that puts the nearest line (within 10 s of the position the viewer sees) at the current position, or nil.
    static func lineOffset(cues: [SubtitleCue], position: Double, offset: Double) -> Double? {
        let target = position + offset
        var best: SubtitleCue?
        for c in cues where abs(c.start - target) <= 10 {
            if best == nil || abs(c.start - target) < abs(best!.start - target) { best = c }
        }
        guard let best else { return nil }
        return ((best.start - position) * 10).rounded() / 10
    }
}
