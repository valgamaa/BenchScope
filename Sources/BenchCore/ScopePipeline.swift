import Foundation

/// Converts raw interleaved 8-bit ADC bytes into calibrated volts, averaging `oversample` raw
/// samples into each output sample. Keeps partial groups between calls so it can be fed from a
/// USB stream in arbitrarily sized chunks.
public final class ScopeConverter {
    public struct ChannelScale {
        public var offsetCounts: Double
        public var voltsPerCount: Double  // includes gain calibration, probe and inversion
        public init(offsetCounts: Double, voltsPerCount: Double) {
            self.offsetCounts = offsetCounts
            self.voltsPerCount = voltsPerCount
        }
    }

    public let interleave: Int
    public let oversample: Int
    public var scales: [ChannelScale]
    public private(set) var clipped: [Bool]
    private var discardBytes: Int
    private var sums: [Int]
    private var groupCount = 0   // raw samples per channel accumulated in current group
    private var phase = 0        // which channel the next byte belongs to

    public init(interleave: Int, oversample: Int, scales: [ChannelScale], discardSamples: Int = ScopeSpec.discardSamples) {
        self.interleave = interleave
        self.oversample = max(1, oversample)
        self.scales = scales
        self.clipped = Array(repeating: false, count: interleave)
        self.discardBytes = discardSamples * interleave
        self.sums = Array(repeating: 0, count: interleave)
    }

    public func resetClipping() { clipped = Array(repeating: false, count: interleave) }

    /// Appends converted samples for each interleaved channel to `out` (out.count == interleave).
    public func feed(_ bytes: UnsafeRawBufferPointer, into out: inout [[Float]]) {
        var start = 0
        if discardBytes > 0 {
            let d = min(discardBytes, bytes.count)
            discardBytes -= d
            start = d
        }
        guard start < bytes.count else { return }
        let n = interleave
        let os = oversample
        let inv = 1.0 / Double(os)
        var localSums = sums
        var gc = groupCount
        var ph = phase
        var clip = clipped
        var i = start
        let count = bytes.count
        while i < count {
            let v = Int(bytes[i])
            if v == 0 || v == 255 { clip[ph] = true }
            localSums[ph] += v
            ph += 1
            if ph == n {
                ph = 0
                gc += 1
                if gc == os {
                    for c in 0..<n {
                        let s = scales[c]
                        let mean = Double(localSums[c]) * inv
                        out[c].append(Float((mean - s.offsetCounts) * s.voltsPerCount))
                        localSums[c] = 0
                    }
                    gc = 0
                }
            }
            i += 1
        }
        sums = localSums
        groupCount = gc
        phase = ph
        clipped = clip
    }

    public func feed(_ data: [UInt8], into out: inout [[Float]]) {
        data.withUnsafeBytes { feed($0, into: &out) }
    }
}

public enum TriggerSlope: String, CaseIterable, Codable, Identifiable {
    case rising = "Rising", falling = "Falling", either = "Either"
    public var id: String { rawValue }
}

public enum TriggerMode: String, CaseIterable, Codable, Identifiable {
    case auto = "Auto", normal = "Normal", single = "Single"
    public var id: String { rawValue }
}

public enum Trigger {
    /// Finds the first crossing of `level` in `range` that matches `slope`, with hysteresis.
    /// Returns a fractional sample index (linear interpolation between samples).
    public static func find(_ s: [Float], level: Float, hysteresis: Float, slope: TriggerSlope,
                            range: Range<Int>) -> Double? {
        let lo = max(1, range.lowerBound)
        let hi = min(s.count, range.upperBound)
        guard lo < hi else { return nil }
        let h = max(hysteresis, 0)
        var armedRise = false
        var armedFall = false
        // Pre-arm from the samples before the range so an edge right at the start is caught.
        let pre = max(0, lo - 64)
        for i in pre..<lo {
            if s[i] < level - h { armedRise = true }
            if s[i] > level + h { armedFall = true }
        }
        for i in lo..<hi {
            let a = s[i - 1], b = s[i]
            if slope != .falling && armedRise && a < level && b >= level {
                return Double(i - 1) + Double((level - a) / (b - a))
            }
            if slope != .rising && armedFall && a > level && b <= level {
                return Double(i - 1) + Double((a - level) / (a - b))
            }
            if b < level - h { armedRise = true }
            if b > level + h { armedFall = true }
        }
        return nil
    }
}

/// One displayed acquisition.
public struct ScopeFrame {
    public var effectiveRate: Double
    /// Samples per channel (index 0 = CH1, 1 = CH2). Empty when the channel is off.
    public var samples: [[Float]]
    /// Sub-sample shift (0..<1): sample k is drawn at time (k - xShift) / rate from the left edge.
    public var xShift: Double
    public var screenSamples: Int
    public var triggered: Bool
    public var clipped: [Bool]
    public var roll: Bool
    public var timestamp: Date

    public init(effectiveRate: Double, samples: [[Float]], xShift: Double = 0, screenSamples: Int,
                triggered: Bool, clipped: [Bool], roll: Bool, timestamp: Date = Date()) {
        self.effectiveRate = effectiveRate
        self.samples = samples
        self.xShift = xShift
        self.screenSamples = screenSamples
        self.triggered = triggered
        self.clipped = clipped
        self.roll = roll
        self.timestamp = timestamp
    }

    public var timeSpan: Double { Double(screenSamples) / effectiveRate }
}

public struct TriggerSettings: Equatable, Codable {
    public var mode: TriggerMode = .auto
    public var source: Int = 0
    public var slope: TriggerSlope = .rising
    public var level: Double = 0
    /// Horizontal trigger position as a fraction of the screen (0 = left edge).
    public var position: Double = 0.5
    public var hysteresis: Double = 0.02
    public init() {}
}

public enum ScopeFramer {
    /// Effective samples to acquire in block mode for a plan.
    public static func blockLength(plan: AcquisitionPlan) -> Int {
        // Two screens give room to find a trigger anywhere in the first screen's worth of data.
        max(plan.screenSamples * 2 + 16, 512)
    }

    /// Cuts a displayable frame out of a block acquisition.
    /// `channelData` holds both channels (an empty array for a disabled channel).
    public static func makeFrame(channelData: [[Float]], plan: AcquisitionPlan, trigger: TriggerSettings,
                                 clipped: [Bool]) -> (frame: ScopeFrame, triggered: Bool) {
        let screen = plan.screenSamples
        let src = channelData.indices.contains(trigger.source) && !channelData[trigger.source].isEmpty
            ? trigger.source : (channelData.firstIndex(where: { !$0.isEmpty }) ?? 0)
        let ref = channelData[src]
        let preSamples = Double(screen) * min(max(trigger.position, 0), 1)
        let searchStart = Int(preSamples.rounded(.up)) + 1
        let searchEnd = ref.count - (screen - Int(preSamples)) - 2
        var trigPos: Double? = nil
        if searchEnd > searchStart {
            trigPos = Trigger.find(ref, level: Float(trigger.level), hysteresis: Float(trigger.hysteresis),
                                   slope: trigger.slope, range: searchStart..<searchEnd)
        }
        var startD: Double
        if let t = trigPos {
            startD = t - preSamples
        } else {
            startD = 0
        }
        startD = max(0, startD)
        let start = Int(startD.rounded(.down))
        let shift = startD - Double(start)
        var out: [[Float]] = []
        for ch in channelData {
            if ch.isEmpty { out.append([]); continue }
            let end = min(ch.count, start + screen + 2)
            out.append(start < end ? Array(ch[start..<end]) : [])
        }
        let frame = ScopeFrame(effectiveRate: plan.effectiveRate, samples: out, xShift: shift,
                               screenSamples: screen, triggered: trigPos != nil, clipped: clipped, roll: false)
        return (frame, trigPos != nil)
    }
}

/// Fixed-capacity history for roll mode.
public struct RollBuffer {
    public private(set) var data: [[Float]]
    public let capacity: Int
    public init(channels: Int, capacity: Int) {
        self.capacity = max(1, capacity)
        data = Array(repeating: [], count: channels)
    }

    public mutating func append(_ new: [[Float]]) {
        for c in 0..<min(data.count, new.count) where !new[c].isEmpty {
            data[c].append(contentsOf: new[c])
            if data[c].count > capacity * 2 {
                data[c].removeFirst(data[c].count - capacity)
            }
        }
    }

    public func snapshot() -> [[Float]] {
        data.map { $0.count > capacity ? Array($0.suffix(capacity)) : $0 }
    }

    public mutating func clear() {
        for c in data.indices { data[c].removeAll(keepingCapacity: true) }
    }
}
