import Foundation

/// A finished logic analyser capture. Bit n of each sample is channel Dn.
/// Immutable after init, so safe to share across threads.
public final class LogicCapture: @unchecked Sendable {
    public let sampleRate: Double
    public let channelCount: Int
    public let samples: [UInt16]
    /// Index of the trigger sample, if a trigger was used.
    public let triggerIndex: Int?
    /// Sample indices where each channel changes value (index i means samples[i] differs from samples[i-1]).
    public let transitions: [[Int]]

    public init(sampleRate: Double, channelCount: Int, samples: [UInt16], triggerIndex: Int? = nil) {
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.samples = samples
        self.triggerIndex = triggerIndex
        var t = Array(repeating: [Int](), count: 16)
        if samples.count > 1 {
            var prev = samples[0]
            for i in 1..<samples.count {
                let cur = samples[i]
                var x = cur ^ prev
                if x != 0 {
                    while x != 0 {
                        let b = x.trailingZeroBitCount
                        t[b].append(i)
                        x &= x - 1
                    }
                    prev = cur
                }
            }
        }
        transitions = t
    }

    public var count: Int { samples.count }
    public var duration: Double { Double(samples.count) / sampleRate }

    @inline(__always)
    public func bit(_ channel: Int, _ i: Int) -> Bool { (samples[i] >> UInt16(channel)) & 1 == 1 }

    /// Index of the first transition at or after sample `i` on `channel`.
    public func nextTransition(_ channel: Int, from i: Int) -> Int? {
        let t = transitions[channel]
        var lo = 0, hi = t.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if t[mid] < i { lo = mid + 1 } else { hi = mid }
        }
        return lo < t.count ? t[lo] : nil
    }

    /// Transitions within [from, to).
    public func transitions(_ channel: Int, in range: Range<Int>) -> ArraySlice<Int> {
        let t = transitions[channel]
        func lower(_ v: Int) -> Int {
            var lo = 0, hi = t.count
            while lo < hi { let m = (lo + hi) / 2; if t[m] < v { lo = m + 1 } else { hi = m } }
            return lo
        }
        return t[lower(range.lowerBound)..<lower(range.upperBound)]
    }

    /// Frequency / duty estimate from transitions in a range.
    public func edgeStats(_ channel: Int, in range: Range<Int>) -> (frequency: Double?, duty: Double?) {
        let ts = Array(transitions(channel, in: range).prefix(100_000))
        guard ts.count >= 3 else { return (nil, nil) }
        var rises: [Int] = []
        var highTotal = 0, lowTotal = 0
        for (k, i) in ts.enumerated() {
            let high = bit(channel, i)
            if high { rises.append(i) }
            if k + 1 < ts.count {
                let w = ts[k + 1] - i
                if high { highTotal += w } else { lowTotal += w }
            }
        }
        var freq: Double? = nil
        if rises.count >= 2 {
            freq = sampleRate * Double(rises.count - 1) / Double(rises.last! - rises.first!)
        }
        let total = highTotal + lowTotal
        return (freq, total > 0 ? Double(highTotal) / Double(total) : nil)
    }
}

public enum LogicCondition: String, CaseIterable, Codable, Identifiable {
    case dontCare = "X", low = "0", high = "1", rising = "↑", falling = "↓", anyEdge = "↕"
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .dontCare: return "Don't care"
        case .low: return "Low"
        case .high: return "High"
        case .rising: return "Rising edge"
        case .falling: return "Falling edge"
        case .anyEdge: return "Any edge"
        }
    }
}

public struct LogicTrigger: Equatable, Codable {
    public var conditions: [LogicCondition] = Array(repeating: .dontCare, count: 16)
    public init() {}

    public var isEnabled: Bool { conditions.contains { $0 != .dontCare } }

    struct Masks {
        var levelMask: UInt16 = 0, levelValue: UInt16 = 0
        var rise: UInt16 = 0, fall: UInt16 = 0, any: UInt16 = 0
        var hasEdge: Bool { rise | fall | any != 0 }
    }

    var masks: Masks {
        var m = Masks()
        for (ch, c) in conditions.enumerated() {
            let b = UInt16(1) << UInt16(ch)
            switch c {
            case .dontCare: break
            case .low: m.levelMask |= b
            case .high: m.levelMask |= b; m.levelValue |= b
            case .rising: m.rise |= b
            case .falling: m.fall |= b
            case .anyEdge: m.any |= b
            }
        }
        return m
    }
}

/// Streams raw fx2lafw data into a capture, handling pre/post trigger buffering.
/// Not thread-safe: callers serialise access (the app guards `feed` with a lock and only
/// reads the result after the USB stream has ended).
public final class LogicAcquirer: @unchecked Sendable {
    public let wide: Bool
    public let totalSamples: Int
    public let preSamples: Int
    private let masks: LogicTrigger.Masks?
    private var buffer: [UInt16] = []
    private var oddByte: UInt8? = nil
    private var prev: UInt16? = nil
    private var triggerAt: Int? = nil
    public private(set) var isDone = false

    public init(wide: Bool, totalSamples: Int, preTriggerFraction: Double, trigger: LogicTrigger?) {
        self.wide = wide
        self.totalSamples = max(16, totalSamples)
        if let t = trigger, t.isEnabled {
            masks = t.masks
            preSamples = Int(Double(self.totalSamples) * min(max(preTriggerFraction, 0), 0.95))
        } else {
            masks = nil
            preSamples = 0
        }
        buffer.reserveCapacity(min(self.totalSamples, 1 << 24) + 65536)
    }

    public var triggered: Bool { masks == nil || triggerAt != nil }
    public var progress: Double {
        if masks != nil && triggerAt == nil { return 0 }
        return min(1, Double(buffer.count) / Double(totalSamples))
    }

    /// Feeds raw bytes. Returns true when the capture is complete.
    @discardableResult
    public func feed(_ bytes: UnsafeRawBufferPointer) -> Bool {
        if isDone { return true }
        var newSamples: [UInt16] = []
        newSamples.reserveCapacity(wide ? bytes.count / 2 + 1 : bytes.count)
        if wide {
            var i = 0
            if let o = oddByte, bytes.count > 0 {
                newSamples.append(UInt16(o) | UInt16(bytes[0]) << 8)
                oddByte = nil
                i = 1
            }
            while i + 1 < bytes.count {
                newSamples.append(UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8)
                i += 2
            }
            if i < bytes.count { oddByte = bytes[i] }
        } else {
            for b in bytes { newSamples.append(UInt16(b)) }
        }
        return append(newSamples)
    }

    @discardableResult
    public func append(_ samples: [UInt16]) -> Bool {
        if isDone { return true }
        guard let m = masks else {
            let need = totalSamples - buffer.count
            buffer.append(contentsOf: samples.prefix(need))
            isDone = buffer.count >= totalSamples
            return isDone
        }
        if triggerAt == nil {
            var p = prev
            for (k, cur) in samples.enumerated() {
                defer { p = cur }
                guard (cur & m.levelMask) == m.levelValue else { continue }
                if m.hasEdge {
                    guard let pv = p else { continue }
                    let rises = ~pv & cur, falls = pv & ~cur, changes = pv ^ cur
                    guard rises & m.rise == m.rise, falls & m.fall == m.fall, changes & m.any == m.any else { continue }
                }
                // Triggered at samples[k]
                buffer.append(contentsOf: samples[..<k])
                if buffer.count > preSamples { buffer.removeFirst(buffer.count - preSamples) }
                triggerAt = buffer.count
                let need = totalSamples - buffer.count
                buffer.append(contentsOf: samples[k...].prefix(need))
                isDone = buffer.count >= totalSamples
                prev = samples.last
                return isDone
            }
            prev = p
            buffer.append(contentsOf: samples)
            // Keep only the pre-trigger window (amortised trimming).
            if buffer.count > preSamples + max(preSamples, 1 << 20) {
                buffer.removeFirst(buffer.count - preSamples)
            }
            return false
        }
        let need = totalSamples - buffer.count
        buffer.append(contentsOf: samples.prefix(need))
        isDone = buffer.count >= totalSamples
        return isDone
    }

    /// Builds the capture from whatever has been collected.
    public func capture(sampleRate: Double, channelCount: Int) -> LogicCapture {
        var data = buffer
        var trig = triggerAt
        if masks != nil && triggerAt == nil && data.count > preSamples {
            data = Array(data.suffix(preSamples))
            trig = nil
        }
        if channelCount < 16 {
            let mask = UInt16((1 << channelCount) - 1)
            for i in data.indices { data[i] &= mask }
        }
        return LogicCapture(sampleRate: sampleRate, channelCount: channelCount, samples: data, triggerIndex: trig)
    }
}

public enum LogicSpec {
    /// Rates fx2lafw can generate (48 MHz or 30 MHz clock divided by an integer <= 1536).
    public static let sampleRates: [Double] = [
        20e3, 25e3, 50e3, 100e3, 200e3, 250e3, 500e3, 1e6, 2e6, 3e6, 4e6, 6e6, 8e6, 12e6, 16e6, 24e6,
    ]

    public static func maxRate(channels: Int) -> Double { channels > 8 ? 12e6 : 24e6 }

    public static let captureLengths: [Int] = [
        10_000, 100_000, 500_000, 1_000_000, 5_000_000, 10_000_000, 25_000_000, 50_000_000, 100_000_000,
    ]

    /// fx2lafw CMD_START payload (flags, delay high, delay low) for a sample rate.
    public static func startCommand(sampleRate: Double, wide: Bool) -> [UInt8]? {
        let rate = Int(sampleRate.rounded())
        guard rate > 0 else { return nil }
        var flags: UInt8 = 0
        var delay = 0
        if 48_000_000 % rate == 0 {
            flags = 1 << 6
            delay = 48_000_000 / rate - 1
            if delay > 1536 { delay = 0 }
        }
        if delay == 0 && 30_000_000 % rate == 0 {
            flags = 0
            delay = 30_000_000 / rate - 1
        }
        guard delay > 0 || rate == 48_000_000 || rate == 30_000_000, delay <= 1536 else { return nil }
        if wide { flags |= 1 << 5 }
        return [flags, UInt8((delay >> 8) & 0xFF), UInt8(delay & 0xFF)]
    }
}
