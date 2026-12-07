import Foundation

/// Generates raw ADC bytes the way the 6022BL would, so the full pipeline can run without hardware.
public final class DemoScopeSource {
    public var rawRate: Double = 1e6
    public var channels = 2
    public var gainIndex = [5, 5]
    private var t: Double = 0
    private var rng = SystemRandomNumberGenerator()
    public var calibrationFrequency: Double = 1000

    public init() {}

    private func volts(channel: Int, time: Double) -> Double {
        if channel == 0 {
            // 1 kHz-ish sine with a little 3rd harmonic and an amplitude-modulated burst.
            let f = 1_234.0
            return 1.2 * sin(2 * .pi * f * time) + 0.15 * sin(2 * .pi * 3 * f * time)
        } else {
            // Probe calibration square wave 0..2 V with finite rise time.
            let period = 1 / calibrationFrequency
            let phase = time.truncatingRemainder(dividingBy: period) / period
            let edge = 0.02
            if phase < edge { return 2 * phase / edge }
            if phase < 0.5 { return 2 }
            if phase < 0.5 + edge { return 2 * (1 - (phase - 0.5) / edge) }
            return 0
        }
    }

    public func next(count: Int) -> [UInt8] {
        var out = [UInt8](repeating: 128, count: count * channels)
        let dt = 1 / rawRate
        for i in 0..<count {
            for c in 0..<channels {
                let range = ScopeSpec.voltRanges[gainIndex[c]]
                let noise = Double(Int.random(in: -2...2, using: &rng)) * 0.4
                let counts = 128 + volts(channel: c, time: t) * range.countsPerVolt + noise
                out[i * channels + c] = UInt8(max(0, min(255, counts.rounded())))
            }
            t += dt
        }
        if t > 1e6 { t = 0 }
        return out
    }
}

/// Generates 16-channel logic data with UART, I2C, SPI and PWM traffic.
public enum DemoLogicSource {
    public static func capture(sampleRate: Double = 4e6, count: Int = 400_000) -> [UInt16] {
        var s = [UInt16](repeating: 0, count: count)
        func set(_ ch: Int, _ from: Int, _ to: Int, _ high: Bool) {
            let b = UInt16(1) << UInt16(ch)
            let lo = max(0, from), hi = min(count, to)
            guard lo < hi else { return }
            for i in lo..<hi { if high { s[i] |= b } else { s[i] &= ~b } }
        }
        // D0: UART 115200 8N1 idle high.
        set(0, 0, count, true)
        let bit = sampleRate / 115_200
        var pos = 2_000.0
        for byte in Array("Hello from BenchScope!\r\n".utf8) + Array("6022BL OK\r\n".utf8) {
            set(0, Int(pos), Int(pos + bit), false)
            for b in 0..<8 { set(0, Int(pos + bit * Double(1 + b)), Int(pos + bit * Double(2 + b)), (byte >> UInt8(b)) & 1 == 1) }
            pos += bit * 10 + bit * 0.5
        }
        // D1 = SCL, D2 = SDA: I2C at 100 kHz writing 0x3C, 0x00, 0xAF then reading one byte.
        set(1, 0, count, true); set(2, 0, count, true)
        let half = Int(sampleRate / 200_000)
        var p = 60_000
        func i2cByte(_ v: Int, ack: Bool) {
            for b in (0..<8).reversed() + [-1] {
                let high = b >= 0 ? (v >> b) & 1 == 1 : !ack
                set(1, p, p + half, false)
                set(2, p + half / 4, p + 2 * half + half / 4, high)
                set(1, p + half, p + 2 * half, true)
                p += 2 * half
            }
            set(1, p, p + half / 2, false)
        }
        set(2, p, p + 2 * half, false); p += half  // START: SDA falls while SCL high
        set(1, p, p + half, false)
        i2cByte(0x3C << 1, ack: true); i2cByte(0x00, ack: true); i2cByte(0xAF, ack: true)
        set(2, p, p + half, false); set(1, p + half / 2, p + 2 * half, true); set(2, p + half, p + 2 * half, true); p += 2 * half // STOP
        p += 20 * half
        set(2, p, p + 2 * half, false); p += half
        set(1, p, p + half, false)
        i2cByte((0x3C << 1) | 1, ack: true); i2cByte(0x42, ack: false)
        set(2, p, p + half, false); set(1, p + half / 2, p + 2 * half, true); set(2, p + half, p + 2 * half, true); p += 2 * half
        // D3 CLK, D4 MOSI, D5 MISO, D6 CS (active low): SPI mode 0 at 500 kHz.
        set(6, 0, count, true)
        let sh = Int(sampleRate / 1_000_000)
        var q = 150_000
        set(6, q - 4 * sh, q + 4 * 16 * sh + 4 * sh, false)
        for (m, r) in [(0x9F, 0xFF), (0x00, 0xEF), (0x00, 0x40), (0x00, 0x18)] {
            for b in (0..<8).reversed() {
                set(4, q, q + 2 * sh, (m >> b) & 1 == 1)
                set(5, q, q + 2 * sh, (r >> b) & 1 == 1)
                set(3, q + sh, q + 2 * sh, true)
                q += 2 * sh
            }
        }
        // D7: 1 kHz PWM, 30% duty.
        let per = Int(sampleRate / 1000)
        var k = 0
        while k < count { set(7, k, k + per * 3 / 10, true); k += per }
        // D8..D15: binary counter.
        for i in 0..<count { s[i] |= UInt16((i / 64) & 0xFF) << 8 }
        return s
    }
}
