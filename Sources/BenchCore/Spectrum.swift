import Foundation

public enum WindowFunction: String, CaseIterable, Codable, Identifiable {
    case rectangular = "Rectangular"
    case hann = "Hann"
    case hamming = "Hamming"
    case blackmanHarris = "Blackman-Harris"
    case flatTop = "Flat top"
    public var id: String { rawValue }

    public func coefficients(_ n: Int) -> [Double] {
        guard n > 1 else { return [1] }
        let d = Double(n - 1)
        return (0..<n).map { i in
            let x = 2 * Double.pi * Double(i) / d
            switch self {
            case .rectangular: return 1
            case .hann: return 0.5 - 0.5 * cos(x)
            case .hamming: return 0.54 - 0.46 * cos(x)
            case .blackmanHarris:
                return 0.35875 - 0.48829 * cos(x) + 0.14128 * cos(2 * x) - 0.01168 * cos(3 * x)
            case .flatTop:
                return 0.21557895 - 0.41663158 * cos(x) + 0.277263158 * cos(2 * x)
                    - 0.083578947 * cos(3 * x) + 0.006947368 * cos(4 * x)
            }
        }
    }
}

public struct Spectrum {
    /// Frequency resolution (Hz per bin).
    public var binWidth: Double
    /// Single-sided RMS amplitude per bin, in volts.
    public var magnitudes: [Double]
    public var sampleRate: Double

    public func dBV(_ i: Int) -> Double { 20 * log10(max(magnitudes[i], 1e-9)) }
    public var nyquist: Double { sampleRate / 2 }

    /// Highest bins away from DC, refined with parabolic interpolation.
    public func peaks(count: Int = 5, minSeparationBins: Int = 3) -> [(frequency: Double, magnitude: Double)] {
        guard magnitudes.count > 4 else { return [] }
        var candidates: [(Int, Double)] = []
        for i in 2..<(magnitudes.count - 1) where magnitudes[i] > magnitudes[i - 1] && magnitudes[i] >= magnitudes[i + 1] {
            candidates.append((i, magnitudes[i]))
        }
        candidates.sort { $0.1 > $1.1 }
        var picked: [(Int, Double)] = []
        for c in candidates {
            if picked.allSatisfy({ abs($0.0 - c.0) >= minSeparationBins }) { picked.append(c) }
            if picked.count == count { break }
        }
        return picked.map { p -> (frequency: Double, magnitude: Double) in
            let (i, mag) = p
            let a = dBV(i - 1), b = dBV(i), c = dBV(i + 1)
            let denom = a - 2 * b + c
            let delta = denom == 0 ? 0 : 0.5 * (a - c) / denom
            return ((Double(i) + delta) * binWidth, mag)
        }
    }

    /// Total harmonic distortion (ratio) of the strongest component, using harmonics 2...10.
    public func thd() -> Double? {
        guard let fund = peaks(count: 1).first, fund.frequency > 0 else { return nil }
        var sumSq = 0.0
        for h in 2...10 {
            let f = fund.frequency * Double(h)
            if f >= nyquist { break }
            let idx = Int((f / binWidth).rounded())
            let lo = max(0, idx - 2), hi = min(magnitudes.count - 1, idx + 2)
            guard lo <= hi else { continue }
            let m = magnitudes[lo...hi].max() ?? 0
            sumSq += m * m
        }
        return sumSq.squareRoot() / fund.magnitude
    }

    public static func compute(_ samples: [Float], sampleRate: Double, window: WindowFunction,
                               maxPoints: Int = 1 << 16) -> Spectrum? {
        guard samples.count >= 64, sampleRate > 0 else { return nil }
        var n = 1
        while n * 2 <= min(samples.count, maxPoints) { n *= 2 }
        let w = window.coefficients(n)
        let wsum = w.reduce(0, +)
        var mean = 0.0
        for i in 0..<n { mean += Double(samples[i]) }
        mean /= Double(n)
        var re = [Double](repeating: 0, count: n)
        var im = [Double](repeating: 0, count: n)
        for i in 0..<n { re[i] = (Double(samples[i]) - mean) * w[i] }
        FFT.transform(&re, &im)
        let half = n / 2
        var mags = [Double](repeating: 0, count: half)
        for i in 0..<half {
            let mag = (re[i] * re[i] + im[i] * im[i]).squareRoot()
            // Peak amplitude = 2|X|/sum(w); RMS = peak / sqrt(2). DC uses |X|/sum(w).
            mags[i] = i == 0 ? abs(mean) : (2 * mag / wsum) / 2.0.squareRoot()
        }
        return Spectrum(binWidth: sampleRate / Double(n), magnitudes: mags, sampleRate: sampleRate)
    }
}

public enum FFT {
    /// In-place iterative radix-2 complex FFT. Count must be a power of two.
    public static func transform(_ re: inout [Double], _ im: inout [Double]) {
        let n = re.count
        guard n > 1 else { return }
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j |= bit
            if i < j { re.swapAt(i, j); im.swapAt(i, j) }
        }
        var len = 2
        while len <= n {
            let ang = -2 * Double.pi / Double(len)
            let wr = cos(ang), wi = sin(ang)
            var i = 0
            while i < n {
                var cr = 1.0, ci = 0.0
                for k in 0..<(len / 2) {
                    let a = i + k, b = a + len / 2
                    let tr = re[b] * cr - im[b] * ci
                    let ti = re[b] * ci + im[b] * cr
                    re[b] = re[a] - tr
                    im[b] = im[a] - ti
                    re[a] += tr
                    im[a] += ti
                    let ncr = cr * wr - ci * wi
                    ci = cr * wi + ci * wr
                    cr = ncr
                }
                i += len
            }
            len <<= 1
        }
    }
}

public enum Resample {
    /// Min/max envelope per output column. `start` and `step` are in input-sample units.
    public static func minMax(_ s: [Float], start: Double, step: Double, columns: Int) -> [(Float, Float)] {
        var out: [(Float, Float)] = []
        out.reserveCapacity(columns)
        guard !s.isEmpty, step > 0 else { return out }
        for c in 0..<columns {
            let a = Int((start + Double(c) * step).rounded(.down))
            let b = Int((start + Double(c + 1) * step).rounded(.down))
            let lo = max(0, a), hi = min(s.count, max(b, a + 1))
            if lo >= hi { out.append((.nan, .nan)); continue }
            var mn = s[lo], mx = s[lo]
            var i = lo + 1
            while i < hi { let v = s[i]; if v < mn { mn = v }; if v > mx { mx = v }; i += 1 }
            out.append((mn, mx))
        }
        return out
    }

    /// Band-limited (Lanczos-windowed sinc) upsampling by an integer factor.
    public static func sinc(_ s: [Float], factor: Int, taps: Int = 8) -> [Float] {
        guard factor > 1, s.count > 1 else { return s }
        let n = s.count
        var out = [Float](repeating: 0, count: (n - 1) * factor + 1)
        for o in 0..<out.count {
            let t = Double(o) / Double(factor)
            let base = Int(t.rounded(.down))
            if Double(base) == t { out[o] = s[base]; continue }
            var acc = 0.0, wsum = 0.0
            for k in (base - taps + 1)...(base + taps) where k >= 0 && k < n {
                let x = t - Double(k)
                let px = Double.pi * x
                let w = (sin(px) / px) * (sin(px / Double(taps)) / (px / Double(taps)))
                acc += w * Double(s[k])
                wsum += w
            }
            out[o] = Float(wsum != 0 ? acc / wsum : 0)
        }
        return out
    }
}
