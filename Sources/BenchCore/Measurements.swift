import Foundation

public struct WaveMeasurements: Equatable {
    public var count = 0
    public var max: Double = 0
    public var min: Double = 0
    public var peakToPeak: Double { max - min }
    public var mean: Double = 0
    public var rms: Double = 0
    /// RMS with the DC component removed.
    public var acRMS: Double = 0
    public var top: Double = 0
    public var base: Double = 0
    public var amplitude: Double { top - base }
    public var period: Double? = nil
    public var frequency: Double? { period.map { 1 / $0 } }
    public var dutyCycle: Double? = nil
    public var positiveWidth: Double? = nil
    public var negativeWidth: Double? = nil
    public var riseTime: Double? = nil
    public var fallTime: Double? = nil
    public init() {}
}

public enum Measure {
    /// Level crossings with hysteresis. Returns fractional sample indices of rising and falling crossings.
    public static func crossings(_ s: [Float], level: Double, hysteresis: Double) -> (rising: [Double], falling: [Double]) {
        var rising: [Double] = []
        var falling: [Double] = []
        guard s.count > 1 else { return ([], []) }
        let lv = Float(level), hy = Float(max(hysteresis, 1e-12))
        // state: -1 below, +1 above, 0 unknown
        var state = 0
        if s[0] < lv - hy { state = -1 } else if s[0] > lv + hy { state = 1 }
        var lastCross = 0.0
        var pendingIndex = -1
        for i in 1..<s.count {
            let a = s[i - 1], b = s[i]
            // Remember the exact crossing of the level itself; confirm it once past the hysteresis band.
            if (a < lv && b >= lv) || (a > lv && b <= lv) {
                lastCross = Double(i - 1) + Double((lv - a) / (b - a))
                pendingIndex = i
            }
            if state != 1 && b > lv + hy {
                if state == -1 && pendingIndex >= 0 { rising.append(lastCross) }
                state = 1
            } else if state != -1 && b < lv - hy {
                if state == 1 && pendingIndex >= 0 { falling.append(lastCross) }
                state = -1
            }
        }
        return (rising, falling)
    }

    public static func measure(_ s: [Float], sampleRate: Double) -> WaveMeasurements {
        var m = WaveMeasurements()
        guard !s.isEmpty else { return m }
        m.count = s.count
        var mx = -Float.infinity, mn = Float.infinity
        var sum = 0.0, sumSq = 0.0
        for v in s {
            if v > mx { mx = v }
            if v < mn { mn = v }
            sum += Double(v)
            sumSq += Double(v) * Double(v)
        }
        m.max = Double(mx)
        m.min = Double(mn)
        m.mean = sum / Double(s.count)
        m.rms = (sumSq / Double(s.count)).squareRoot()
        m.acRMS = Swift.max(0, sumSq / Double(s.count) - m.mean * m.mean).squareRoot()

        // Top/base via histogram modes (good for pulses); fall back to max/min (good for sines).
        let range = m.max - m.min
        m.top = m.max
        m.base = m.min
        if range > 0 {
            let bins = 128
            var hist = [Int](repeating: 0, count: bins)
            for v in s {
                let b = Swift.min(bins - 1, Int((Double(v) - m.min) / range * Double(bins)))
                hist[b] += 1
            }
            let half = bins / 2
            let upper = hist[half...].enumerated().max(by: { $0.element < $1.element })!
            let lower = hist[..<half].enumerated().max(by: { $0.element < $1.element })!
            let threshold = s.count / 20
            if upper.element > threshold { m.top = m.min + (Double(half + upper.offset) + 0.5) / Double(bins) * range }
            if lower.element > threshold { m.base = m.min + (Double(lower.offset) + 0.5) / Double(bins) * range }
        }
        let amp = m.top - m.base
        guard amp > 0, sampleRate > 0 else { return m }
        let mid = (m.top + m.base) / 2
        let hyst = amp * 0.1
        let c = crossings(s, level: mid, hysteresis: hyst)
        let dt = 1 / sampleRate
        if c.rising.count >= 2 {
            m.period = (c.rising.last! - c.rising.first!) / Double(c.rising.count - 1) * dt
        } else if c.falling.count >= 2 {
            m.period = (c.falling.last! - c.falling.first!) / Double(c.falling.count - 1) * dt
        }
        // Pulse widths: pair each rising edge with the next falling edge and vice versa.
        var pos: [Double] = [], neg: [Double] = []
        var fi = 0
        for r in c.rising {
            while fi < c.falling.count && c.falling[fi] <= r { fi += 1 }
            if fi < c.falling.count { pos.append(c.falling[fi] - r) }
        }
        var ri = 0
        for f in c.falling {
            while ri < c.rising.count && c.rising[ri] <= f { ri += 1 }
            if ri < c.rising.count { neg.append(c.rising[ri] - f) }
        }
        if !pos.isEmpty { m.positiveWidth = pos.reduce(0, +) / Double(pos.count) * dt }
        if !neg.isEmpty { m.negativeWidth = neg.reduce(0, +) / Double(neg.count) * dt }
        if let p = m.positiveWidth, let n = m.negativeWidth, p + n > 0 { m.dutyCycle = p / (p + n) }

        // Rise / fall time 10%..90%.
        let l10 = m.base + 0.1 * amp, l90 = m.base + 0.9 * amp
        let c10 = crossings(s, level: l10, hysteresis: amp * 0.04)
        let c90 = crossings(s, level: l90, hysteresis: amp * 0.04)
        m.riseTime = edgeTime(from: c10.rising, to: c90.rising).map { $0 * dt }
        m.fallTime = edgeTime(from: c90.falling, to: c10.falling).map { $0 * dt }
        return m
    }

    /// Average distance from each `to` crossing back to the latest preceding `from` crossing.
    private static func edgeTime(from: [Double], to: [Double]) -> Double? {
        var total = 0.0, n = 0
        var j = 0
        for t in to {
            while j + 1 < from.count && from[j + 1] < t { j += 1 }
            if j < from.count && from[j] < t {
                total += t - from[j]
                n += 1
            }
        }
        return n > 0 ? total / Double(n) : nil
    }
}

/// SI formatting helpers.
public enum SI {
    public static func format(_ value: Double, unit: String, digits: Int = 3) -> String {
        guard value.isFinite else { return "--" }
        if value == 0 { return "0 \(unit)" }
        let prefixes: [(Double, String)] = [(1e9, "G"), (1e6, "M"), (1e3, "k"), (1, ""), (1e-3, "m"), (1e-6, "µ"), (1e-9, "n"), (1e-12, "p")]
        let a = abs(value)
        let (scale, p) = prefixes.first(where: { a >= $0.0 * 0.9995 }) ?? prefixes.last!
        let v = value / scale
        let intDigits = abs(v) >= 100 ? 3 : abs(v) >= 10 ? 2 : 1
        let decimals = Swift.max(0, digits - intDigits)
        return String(format: "%.\(decimals)f", v) + " " + p + unit
    }
}
