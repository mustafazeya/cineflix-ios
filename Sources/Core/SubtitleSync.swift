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
        // A small excess is another cut or credits, not a frame-rate change, so it is left alone.
        if last <= duration * 1.015 + 3 {
            return duration >= 1200 && last < 0.45 * duration ? .tooShort : .ok
        }
        for k in scales where last * k <= duration + 3 && last * k >= 0.95 * duration {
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

    /// Two sync points (video position `t`, delay `o` that fits there) give a stretch and delay that fit both.
    /// Nil when the points are under 5 minutes apart, the delays differ by under 0.3 s, or the drift is over 10%.
    static func driftFix(t1: Double, o1: Double, t2: Double, o2: Double, scale: Double) -> (scale: Double, offset: Double)? {
        guard t2 - t1 >= 300, abs(o2 - o1) >= 0.3 else { return nil }
        let m = (o2 - o1) / (t2 - t1)
        guard abs(m) <= 0.1 else { return nil }
        let offset = (o1 - m * t1) / (1 + m)
        return (scale / (1 + m), (offset * 10).rounded() / 10)
    }
}
