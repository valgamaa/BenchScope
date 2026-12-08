import Foundation

/// One vertical sensitivity step of the 6022 front end.
public struct VoltRange: Hashable, Identifiable {
    /// Index 0...7; also the index used for EEPROM calibration tables.
    public let index: Int
    public let voltsPerDiv: Double
    /// Value sent with vendor request 0xE0 / 0xE1 (1, 2, 5 or 10).
    public let hwGain: UInt8
    /// ADC counts per volt at the BNC input (x1 probe), before calibration.
    public let countsPerVolt: Double
    public var id: Int { index }
}

/// Sample rate the firmware can produce, with its 0xE2 request id.
public struct RawRate: Hashable {
    public let rate: Double
    public let id: UInt8
}

/// How a timebase setting maps onto the hardware.
public struct AcquisitionPlan: Equatable {
    public var rawRate: Double
    public var rateID: UInt8
    /// Number of raw samples averaged into one displayed sample.
    public var oversample: Int
    public var effectiveRate: Double { rawRate / Double(oversample) }
    /// Effective samples spanning the 10 horizontal divisions.
    public var screenSamples: Int
    /// True for slow timebases where the display scrolls continuously.
    public var roll: Bool
    public var channels: Int

    public init(rawRate: Double, rateID: UInt8, oversample: Int, screenSamples: Int, roll: Bool, channels: Int) {
        self.rawRate = rawRate
        self.rateID = rateID
        self.oversample = oversample
        self.screenSamples = screenSamples
        self.roll = roll
        self.channels = channels
    }
}

public enum ScopeSpec {
    public static let divisionsX = 10
    public static let divisionsY = 8
    /// Samples dropped at the start of every acquisition (FIFO settling).
    public static let discardSamples = 2048

    // V/div:            20m   50m  100m   200m   500m     1V     2V     5V
    // HW gain:          x10   x10   x10    x5     x2     x1     x1     x1
    // counts / volt:    250   250   250  126.25  49.5  24.75  24.75  24.75
    public static let voltRanges: [VoltRange] = [
        VoltRange(index: 0, voltsPerDiv: 0.02, hwGain: 10, countsPerVolt: 250),
        VoltRange(index: 1, voltsPerDiv: 0.05, hwGain: 10, countsPerVolt: 250),
        VoltRange(index: 2, voltsPerDiv: 0.1, hwGain: 10, countsPerVolt: 250),
        VoltRange(index: 3, voltsPerDiv: 0.2, hwGain: 5, countsPerVolt: 126.25),
        VoltRange(index: 4, voltsPerDiv: 0.5, hwGain: 2, countsPerVolt: 49.5),
        VoltRange(index: 5, voltsPerDiv: 1.0, hwGain: 1, countsPerVolt: 24.75),
        VoltRange(index: 6, voltsPerDiv: 2.0, hwGain: 1, countsPerVolt: 24.75),
        VoltRange(index: 7, voltsPerDiv: 5.0, hwGain: 1, countsPerVolt: 24.75),
    ]

    /// Rates supported by the Ho-Ro DSO6022BL firmware.
    public static let rawRates: [RawRate] = [
        RawRate(rate: 20e3, id: 102), RawRate(rate: 32e3, id: 103), RawRate(rate: 40e3, id: 104),
        RawRate(rate: 50e3, id: 105), RawRate(rate: 64e3, id: 106), RawRate(rate: 100e3, id: 110),
        RawRate(rate: 128e3, id: 113), RawRate(rate: 200e3, id: 120), RawRate(rate: 400e3, id: 140),
        RawRate(rate: 500e3, id: 150), RawRate(rate: 640e3, id: 164), RawRate(rate: 1e6, id: 1),
        RawRate(rate: 2e6, id: 2), RawRate(rate: 3e6, id: 3), RawRate(rate: 4e6, id: 4),
        RawRate(rate: 5e6, id: 5), RawRate(rate: 6e6, id: 6), RawRate(rate: 8e6, id: 8),
        RawRate(rate: 10e6, id: 10), RawRate(rate: 12e6, id: 12), RawRate(rate: 15e6, id: 15),
        RawRate(rate: 16e6, id: 16), RawRate(rate: 24e6, id: 24), RawRate(rate: 30e6, id: 30),
    ]

    /// Highest rate that streams reliably over USB 2.0 for the given channel count.
    public static func maxRawRate(channels: Int) -> Double { channels == 1 ? 30e6 : 15e6 }

    /// Highest rate used as the base for oversampling (best ADC linearity).
    public static let oversampleBaseRate = 10e6
    public static let maxOversample = 200
    /// Target number of effective samples per screen.
    public static let targetScreenSamples = 10_000
    /// Timebases at or above this value use roll mode.
    public static let rollThreshold = 0.1

    /// Timebases in s/div (1-2-5 sequence).
    public static let timebases: [Double] = {
        var out: [Double] = []
        var decade = 1e-8
        while decade < 20 {
            for m in [1.0, 2.0, 5.0] {
                let v = decade * m
                if v >= 49e-9 && v <= 10.0001 { out.append((v * 1e12).rounded() / 1e12) }
            }
            decade *= 10
        }
        return out
    }()

    public static func plan(timebase: Double, channels: Int) -> AcquisitionPlan {
        let span = timebase * Double(divisionsX)
        let needEff = Double(targetScreenSamples) / span
        let maxRaw = maxRawRate(channels: channels)
        let usable = rawRates.filter { $0.rate <= maxRaw + 1 }
        var chosen = usable.last!
        var os = 1
        if needEff >= oversampleBaseRate {
            chosen = usable.first(where: { $0.rate >= needEff }) ?? usable.last!
            os = 1
        } else {
            // Largest rate <= base rate whose oversampling factor stays <= max.
            let candidates = usable.filter {
                $0.rate <= oversampleBaseRate + 1 && $0.rate / needEff <= Double(maxOversample) + 1e-9
            }
            if let best = candidates.last {
                chosen = best
                os = max(1, Int(best.rate / needEff))
            } else {
                chosen = usable.first!
                os = maxOversample
            }
        }
        let eff = chosen.rate / Double(os)
        let screen = max(2, Int((eff * span).rounded()))
        return AcquisitionPlan(rawRate: chosen.rate, rateID: chosen.id, oversample: os,
                               screenSamples: screen, roll: timebase >= rollThreshold - 1e-12,
                               channels: channels)
    }

    /// Calibration output frequencies supported by firmware >= 0x0209.
    public static let calibrationFrequencies: [Double] = [
        32, 40, 50, 60, 80, 100, 120, 160, 200, 250, 300, 400, 440, 500, 600, 660, 800,
        1000, 1200, 1600, 2000, 2500, 3000, 4000, 5000, 6000, 8000,
        10e3, 12e3, 16e3, 20e3, 25e3, 30e3, 40e3, 50e3, 60e3, 80e3, 100e3,
    ]

    /// Encodes a calibration frequency for vendor request 0xE6.
    public static func calibrationCode(frequency f: Double) -> UInt8? {
        let hz = Int(f.rounded())
        if hz >= 1000 && hz % 1000 == 0 && hz / 1000 <= 100 { return UInt8(hz / 1000) }
        if hz == 32 { return 103 }
        if hz >= 40 && hz <= 1000 && hz % 10 == 0 { return UInt8(100 + hz / 10) }
        if hz >= 100 && hz <= 5500 && hz % 100 == 0 { return UInt8(200 + hz / 100) }
        return nil
    }
}

/// Per-device calibration: ADC zero offsets (in counts) and gain correction factors.
public struct ScopeCalibration: Codable, Equatable {
    /// offsets[speed][gainIndex][channel]; speed 0 = < 30 MS/s, 1 = >= 30 MS/s.
    public var offsets: [[[Double]]]
    /// gains[gainIndex][channel]
    public var gains: [[Double]]

    public init() {
        offsets = Array(repeating: Array(repeating: [128.0, 128.0], count: 8), count: 2)
        gains = Array(repeating: [1.0, 1.0], count: 8)
    }

    /// Decodes the 80-byte calibration block stored in EEPROM at offset 8.
    /// Layout: off.ls[16], off.hs[16], gain[16], fine.ls[16], fine.hs[16]; each [gain][channel].
    public init(eeprom b: [UInt8]) {
        self.init()
        guard b.count >= 48 else { return }
        func valid(_ v: UInt8) -> Bool { v != 0 && v != 0xFF }
        for speed in 0..<2 {
            for g in 0..<8 {
                for ch in 0..<2 {
                    let i = g * 2 + ch
                    let raw = b[speed * 16 + i]
                    let fineIndex = 48 + speed * 16 + i
                    let fine: UInt8 = b.count > fineIndex ? b[fineIndex] : 0
                    if valid(raw) {
                        var off = Double(raw)
                        if valid(fine) { off += (Double(fine) - 128) / 250.0 }
                        offsets[speed][g][ch] = off
                    }
                }
            }
        }
        for g in 0..<8 {
            for ch in 0..<2 {
                let v = b[32 + g * 2 + ch]
                if valid(v) { gains[g][ch] = 1.0 + (Double(v) - 128) / 500.0 }
            }
        }
    }

    /// Encodes back into the 80-byte EEPROM layout.
    public func eepromBytes() -> [UInt8] {
        var out = [UInt8](repeating: 0xFF, count: 80)
        for speed in 0..<2 {
            for g in 0..<8 {
                for ch in 0..<2 {
                    let i = g * 2 + ch
                    let off = offsets[speed][g][ch]
                    guard off > 96 && off < 160 else { continue }
                    let whole = off.rounded()
                    out[speed * 16 + i] = UInt8(whole)
                    out[48 + speed * 16 + i] = UInt8(max(1, min(254, (128 + 250 * (off - whole)).rounded())))
                }
            }
        }
        for g in 0..<8 {
            for ch in 0..<2 {
                let gain = gains[g][ch]
                if gain >= 0.75 && gain <= 1.25 {
                    out[32 + g * 2 + ch] = UInt8((128 + 500 * (gain - 1)).rounded())
                }
            }
        }
        return out
    }

    public func offset(channel: Int, gainIndex: Int, rawRate: Double) -> Double {
        offsets[rawRate >= 30e6 ? 1 : 0][gainIndex][channel]
    }

    public func gain(channel: Int, gainIndex: Int) -> Double { gains[gainIndex][channel] }
}
