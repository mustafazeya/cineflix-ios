import Foundation

/// A stretch of the video's speech: one flag per 0.1 s bin (1 = people speak), starting at `t0` seconds on the video's clock.
nonisolated struct SpeechWindow: Sendable {
    var sp: [UInt8]
    var t0: Double
}

/// The best fit of a subtitle file's own lines (as downloaded) to the speech: `ratio` is the speed the lines need (the controller scale) and
/// `offset` the delay in seconds. A line is shown at `start * ratio - offset` on the video's clock.
nonisolated struct AlignResult: Sendable {
    var ratio: Double
    var offset: Double
    var S: Double
    var z: Double
    var per: [Double]
    var ok: Bool
}

/// Matches when people speak in the video's sound with when subtitle lines are shown, at every delay from -2 to +2 minutes. The TV app does
/// the same in js/autosync.js (speechOf, curveOf, solve) and the numbers are meant to be identical.
nonisolated enum SubtitleAlign {
    /// Seconds per level sample.
    static let bin = 0.1
    /// The match is looked for this far either side.
    static let maxLag = 120.0
    /// Seconds of sound read from a file per window.
    static let fileWindow = 100.0
    /// Fewest bins a window needs.
    static let minBins = 600
    /// Speeds tried: the file's own, then the usual frame-rate ratios.
    static let solveRatios: [Double] = [1, 1.001, 0.999, 1.0427, 1.0417, 0.96, 0.95904]

    /// JS `Math.round`: halves go up.
    private static func jsRound(_ x: Double) -> Double { (x + 0.5).rounded(.down) }

    // MARK: Speech

    /// Speech (1) or not (0) per bin from the loudness levels (NaN = missing): louder than the middle between the quiet and the loud parts
    /// of the window, with short gaps closed. Nil for fewer than 600 bins, too many missing, or flat sound.
    static func speechOf(_ levels: [Double]) -> [UInt8]? {
        let n = levels.count
        guard n >= minBins else { return nil }
        var x = [Double](repeating: 0, count: n)
        var last = 0.0
        var missing = 0
        for i in 0..<n {
            let v = levels[i]
            if v.isNaN { missing += 1; x[i] = last } else { x[i] = log(v + 1e-4); last = x[i] }
        }
        if Double(missing) > Double(n) * 0.25 { return nil }
        let sorted = x.sorted()
        let lo = sorted[Int((Double(n) * 0.3).rounded(.down))]
        let hi = sorted[Int((Double(n) * 0.85).rounded(.down))]
        if hi - lo < 0.4 { return nil }
        let thr = (lo + hi) / 2
        var sp = [UInt8](repeating: 0, count: n)
        for i in 0..<n where x[i] > thr { sp[i] = 1 }
        var sm = [UInt8](repeating: 0, count: n)
        for i in 0..<n {
            var c = 0
            for j in max(0, i - 3)...min(n - 1, i + 3) { c += Int(sp[j]) }
            if c >= 2 { sm[i] = 1 }
        }
        return sm
    }

    // MARK: Correlation

    private static func fft(_ re: inout [Double], _ im: inout [Double], inverse: Bool) {
        let n = re.count
        re.withUnsafeMutableBufferPointer { re in
            im.withUnsafeMutableBufferPointer { im in
                var j = 0
                for i in 1..<n {
                    var bit = n >> 1
                    while j & bit != 0 { j ^= bit; bit >>= 1 }
                    j ^= bit
                    if i < j { re.swapAt(i, j); im.swapAt(i, j) }
                }
                var len = 2
                while len <= n {
                    let ang = 2 * Double.pi / Double(len) * (inverse ? -1 : 1)
                    let wr = cos(ang), wi = sin(ang)
                    let half = len / 2
                    var i = 0
                    while i < n {
                        var cr = 1.0, ci = 0.0
                        for k in 0..<half {
                            let a = i + k, b = i + k + half
                            let ur = re[a], ui = im[a]
                            let vr = re[b] * cr - im[b] * ci
                            let vi = re[b] * ci + im[b] * cr
                            re[a] = ur + vr; im[a] = ui + vi
                            re[b] = ur - vr; im[b] = ui - vi
                            let nr = cr * wr - ci * wi
                            ci = cr * wi + ci * wr
                            cr = nr
                        }
                        i += len
                    }
                    len <<= 1
                }
                if inverse { let d = Double(n); for i in 0..<n { re[i] /= d; im[i] /= d } }
            }
        }
    }

    /// dots[lag] = sum over i of b[i] * a[i + lag], for lag 0 ... m - n (the array is longer, only those are meaningful).
    private static func correlate(_ a: [UInt8], _ b: [UInt8], _ m: Int, _ n: Int) -> [Double] {
        var size = 1
        while size < m + n { size <<= 1 }
        var ar = [Double](repeating: 0, count: size), ai = ar, br = ar, bi = ar
        for i in 0..<m { ar[i] = Double(a[i]) }
        for i in 0..<n { br[i] = Double(b[i]) }
        fft(&ar, &ai, inverse: false)
        fft(&br, &bi, inverse: false)
        for i in 0..<size {
            let re = ar[i] * br[i] + ai[i] * bi[i]
            let im = ai[i] * br[i] - ar[i] * bi[i]
            ar[i] = re; ai[i] = im
        }
        fft(&ar, &ai, inverse: true)
        return ar
    }

    /// Match (correlation) of the speech signal with the lines at every delay -maxLag...+maxLag in 0.1 s steps: 2 * 1200 + 1 values.
    /// The lines are given in seconds on their own clock, scaled by `ratio`.
    static func curveOf(_ sp: [UInt8], _ cues: [SubtitleCue], t0: Double, ratio: Double) -> [Double] {
        let n = sp.count
        let L = Int(jsRound(maxLag / bin))
        let m = n + 2 * L
        var act = [UInt8](repeating: 0, count: m)
        let base = t0 - maxLag
        let md = Double(m)
        for c in cues {
            let a = ((c.start * ratio - base) / bin).rounded(.down)
            let b = ((c.end * ratio - base) / bin).rounded(.up)
            if b < 0 || a >= md || a.isNaN || b.isNaN { continue }
            let lo = Int(max(0, a)), hi = Int(min(md - 1, b))
            if lo <= hi { for k in lo...hi { act[k] = 1 } }
        }
        var sv = 0
        for i in 0..<n { sv += Int(sp[i]) }
        let mv = Double(sv) / Double(n)
        let vv = mv - mv * mv
        var r = [Double](repeating: 0, count: 2 * L + 1)
        if vv <= 0.01 { return r }
        var pre = [Double](repeating: 0, count: m + 1)
        for i in 0..<m { pre[i + 1] = pre[i] + Double(act[i]) }
        let dots = correlate(act, sp, m, n)
        let nd = Double(n)
        for lag in 0...(2 * L) {
            let ma = (pre[lag + n] - pre[lag]) / nd
            let va = ma - ma * ma
            r[lag] = va > 0.0004 ? (dots[lag] / nd - mv * ma) / (vv * va).squareRoot() : 0
        }
        return r
    }

    // MARK: Solve

    /// The best fit of a file's lines (as downloaded) to the speech windows. The delay is the one at which the summed match of all windows
    /// peaks, tried at the file's own speed and at the usual frame-rate ratios (plus `extraRatio`, video length over the last line, when it is
    /// within 10% and not about 1). A different speed has to be clearly better than the plain one. Nil when there is nothing to match.
    static func solve(_ wins: [SpeechWindow], _ cues: [SubtitleCue], extraRatio: Double? = nil) -> AlignResult? {
        let wins = wins.filter { !$0.sp.isEmpty }
        guard !wins.isEmpty, !cues.isEmpty else { return nil }
        var ratios = solveRatios
        if let e = extraRatio, e > 0.9, e < 1.1, abs(e - 1) > 0.003 { ratios.append(e) }
        let L = Int(jsRound(maxLag / bin))
        var best: AlignResult?
        var plain: AlignResult?
        for ratio in ratios {
            var sum = [Double](repeating: 0, count: 2 * L + 1)
            let curves = wins.map { curveOf($0.sp, cues, t0: $0.t0, ratio: ratio) }
            let cn = Double(curves.count)
            for cv in curves { for k in 0..<cv.count { sum[k] += cv[k] / cn } }
            var peak = 0
            var mean = 0.0
            for k in 0..<sum.count { mean += sum[k]; if sum[k] > sum[peak] { peak = k } }
            mean /= Double(sum.count)
            var sd = 0.0
            for k in 0..<sum.count { sd += (sum[k] - mean) * (sum[k] - mean) }
            sd = (sd / Double(sum.count)).squareRoot()
            let z = sd > 0 ? (sum[peak] - mean) / sd : 0
            var delta = Double(peak - L) * bin
            if peak > 0 && peak < sum.count - 1 {
                let d = sum[peak - 1] - 2 * sum[peak] + sum[peak + 1]
                if d < 0 { delta += (0.5 * (sum[peak - 1] - sum[peak + 1]) / d) * bin }
            }
            let per = curves.map { $0[peak] }
            let strong = per.filter { $0 >= 0.2 }.count
            let need = min(wins.count, max(2, Int((Double(wins.count) * 0.66).rounded(.up))))
            let res = AlignResult(ratio: ratio, offset: jsRound(delta * 10) / 10, S: sum[peak], z: z, per: per,
                                  ok: sum[peak] >= 0.3 && z >= 5 && strong >= need)
            if ratio == 1 { plain = res }
            if best == nil || res.S > best!.S { best = res }
        }
        if let plain, plain.ok, let b = best, b.ratio != plain.ratio, b.S < plain.S + 0.08 { best = plain }
        return best
    }
}
