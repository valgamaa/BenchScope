import Foundation

public struct DecodedItem: Identifiable, Equatable {
    public enum Kind: String, Codable { case data, address, start, stop, ack, nack, error, info }
    public let id = UUID()
    public var start: Int
    public var end: Int
    public var text: String
    public var kind: Kind
    public var value: Int?
    /// Sub-row within the decoder lane (e.g. 0 = MOSI, 1 = MISO).
    public var row: Int

    public init(start: Int, end: Int, text: String, kind: Kind, value: Int? = nil, row: Int = 0) {
        self.start = start
        self.end = end
        self.text = text
        self.kind = kind
        self.value = value
        self.row = row
    }

    public static func == (a: DecodedItem, b: DecodedItem) -> Bool {
        a.start == b.start && a.end == b.end && a.text == b.text && a.kind == b.kind && a.row == b.row
    }
}

public enum Parity: String, CaseIterable, Codable, Identifiable {
    case none = "None", even = "Even", odd = "Odd"
    public var id: String { rawValue }
}

public enum DecoderConfig: Equatable, Codable {
    case uart(UARTConfig)
    case i2c(I2CConfig)
    case spi(SPIConfig)

    public var name: String {
        switch self {
        case .uart(let c): return "UART D\(c.channel) \(c.baud)"
        case .i2c(let c): return "I²C SCL D\(c.scl) SDA D\(c.sda)"
        case .spi(let c): return "SPI CLK D\(c.clk)"
        }
    }

    public var rowNames: [String] {
        switch self {
        case .uart: return ["UART"]
        case .i2c: return ["I²C"]
        case .spi(let c):
            var r: [String] = []
            if c.mosi != nil { r.append("MOSI") }
            if c.miso != nil { r.append("MISO") }
            return r.isEmpty ? ["SPI"] : r
        }
    }

    public func decode(_ cap: LogicCapture) -> [DecodedItem] {
        switch self {
        case .uart(let c): return UARTDecoder.decode(cap, c)
        case .i2c(let c): return I2CDecoder.decode(cap, c)
        case .spi(let c): return SPIDecoder.decode(cap, c)
        }
    }
}

// MARK: - Formatting

public enum DataFormat: String, CaseIterable, Codable, Identifiable {
    case hex = "Hex", decimal = "Dec", ascii = "ASCII", binary = "Bin"
    public var id: String { rawValue }

    public func format(_ v: Int, bits: Int = 8) -> String {
        switch self {
        case .hex:
            let h = String(v, radix: 16, uppercase: true)
            return "0x" + String(repeating: "0", count: max(0, (bits + 3) / 4 - h.count)) + h
        case .decimal: return String(v)
        case .binary:
            let s = String(v, radix: 2)
            return String(repeating: "0", count: max(0, bits - s.count)) + s
        case .ascii:
            if v >= 32 && v < 127, let u = UnicodeScalar(v) { return "'\(Character(u))'" }
            switch v {
            case 10: return "\\n"
            case 13: return "\\r"
            case 9: return "\\t"
            default: return DataFormat.hex.format(v)
            }
        }
    }
}

// MARK: - UART

public struct UARTConfig: Equatable, Codable {
    public var channel: Int = 0
    public var baud: Int = 115_200
    public var dataBits: Int = 8
    public var parity: Parity = .none
    public var stopBits: Double = 1
    public var inverted: Bool = false
    public var format: DataFormat = .hex
    public init() {}
}

public enum UARTDecoder {
    public static let standardBauds = [300, 600, 1200, 2400, 4800, 9600, 14400, 19200, 28800, 31250, 38400,
                                       57600, 74880, 115_200, 230_400, 250_000, 460_800, 500_000, 921_600,
                                       1_000_000, 1_500_000, 2_000_000, 3_000_000]

    /// Estimates the baud rate from the shortest pulse on the channel.
    public static func guessBaud(_ cap: LogicCapture, channel: Int) -> Int? {
        let t = cap.transitions[channel]
        guard t.count >= 4 else { return nil }
        var widths: [Int] = []
        for k in 1..<min(t.count, 20_000) { widths.append(t[k] - t[k - 1]) }
        widths.sort()
        // Use a low percentile to ignore glitches.
        let w = Double(widths[min(widths.count - 1, widths.count / 50)])
        guard w > 0 else { return nil }
        let raw = cap.sampleRate / w
        let best = standardBauds.min(by: { abs(Double($0) - raw) < abs(Double($1) - raw) })!
        return abs(Double(best) - raw) / raw < 0.12 ? best : Int(raw.rounded())
    }

    public static func decode(_ cap: LogicCapture, _ c: UARTConfig) -> [DecodedItem] {
        guard c.channel < 16, c.baud > 0, cap.count > 0 else { return [] }
        let bitLen = cap.sampleRate / Double(c.baud)
        guard bitLen >= 2 else {
            return [DecodedItem(start: 0, end: cap.count - 1, text: "Sample rate too low for \(c.baud) baud", kind: .error)]
        }
        let idle = !c.inverted
        func level(_ i: Int) -> Bool {
            let b = cap.bit(c.channel, min(max(i, 0), cap.count - 1))
            return b
        }
        var items: [DecodedItem] = []
        let parityBits = c.parity == .none ? 0 : 1
        let frameBits = 1 + c.dataBits + parityBits
        var pos = 0
        // Wait for the line to be idle first.
        while pos < cap.count && level(pos) != idle {
            guard let n = cap.nextTransition(c.channel, from: pos + 1) else { return items }
            pos = n
        }
        while true {
            // Next transition from idle to start-bit level.
            guard var s = cap.nextTransition(c.channel, from: pos) else { break }
            if level(s) == idle {
                guard let s2 = cap.nextTransition(c.channel, from: s + 1) else { break }
                s = s2
            }
            let mid0 = Double(s) + bitLen * 0.5
            if Int(mid0) >= cap.count { break }
            if level(Int(mid0)) == idle { pos = s + 1; continue } // glitch
            var value = 0
            var ones = 0
            for b in 0..<c.dataBits {
                let idx = Int(Double(s) + bitLen * (1.5 + Double(b)))
                if idx >= cap.count { return items }
                let bitHigh = level(idx) == idle  // idle-high polarity: high = 1
                if bitHigh { value |= 1 << b; ones += 1 }
            }
            var err: String? = nil
            if c.parity != .none {
                let idx = Int(Double(s) + bitLen * (1.5 + Double(c.dataBits)))
                if idx >= cap.count { break }
                let p = level(idx) == idle
                let total = ones + (p ? 1 : 0)
                let ok = c.parity == .even ? total % 2 == 0 : total % 2 == 1
                if !ok { err = "Parity error" }
            }
            let stopIdx = Int(Double(s) + bitLen * (Double(frameBits) + 0.5))
            if stopIdx >= cap.count { break }
            if level(stopIdx) != idle { err = err ?? "Framing error" }
            let end = Int(Double(s) + bitLen * (Double(frameBits) + c.stopBits))
            let text = c.format.format(value, bits: c.dataBits)
            items.append(DecodedItem(start: s, end: min(end, cap.count - 1),
                                     text: err.map { "\(text) (\($0))" } ?? text,
                                     kind: err == nil ? .data : .error, value: value))
            pos = stopIdx
        }
        return items
    }
}

// MARK: - I2C

public struct I2CConfig: Equatable, Codable {
    public var scl: Int = 1
    public var sda: Int = 2
    public var format: DataFormat = .hex
    public init() {}
}

public enum I2CDecoder {
    public static func decode(_ cap: LogicCapture, _ c: I2CConfig) -> [DecodedItem] {
        guard c.scl < 16, c.sda < 16, cap.count > 1 else { return [] }
        let ts = cap.transitions[c.scl], td = cap.transitions[c.sda]
        var items: [DecodedItem] = []
        var i = 0, j = 0
        var scl = cap.bit(c.scl, 0), sda = cap.bit(c.sda, 0)
        var inFrame = false
        var bits: [Bool] = []
        var byteStart = 0
        var isAddress = false
        var lastRise = 0
        while i < ts.count || j < td.count {
            // Process SDA changes before SCL changes that happen at the same sample.
            let nextSCL = i < ts.count ? ts[i] : Int.max
            let nextSDA = j < td.count ? td[j] : Int.max
            if nextSDA <= nextSCL {
                let idx = nextSDA
                j += 1
                let newSDA = cap.bit(c.sda, idx)
                if scl {
                    if !newSDA {
                        // START or repeated START
                        items.append(DecodedItem(start: idx, end: idx, text: inFrame ? "Sr" : "S", kind: .start))
                        inFrame = true
                        isAddress = true
                        bits.removeAll()
                    } else if inFrame {
                        items.append(DecodedItem(start: idx, end: idx, text: "P", kind: .stop))
                        inFrame = false
                        bits.removeAll()
                    }
                }
                sda = newSDA
            } else {
                let idx = nextSCL
                i += 1
                let newSCL = cap.bit(c.scl, idx)
                if newSCL && !scl && inFrame {
                    // Rising edge: sample SDA
                    if bits.isEmpty { byteStart = idx }
                    bits.append(sda)
                    lastRise = idx
                    if bits.count == 8 {
                        var v = 0
                        for b in bits { v = (v << 1) | (b ? 1 : 0) }
                        if isAddress {
                            let addr = v >> 1
                            let read = v & 1 == 1
                            items.append(DecodedItem(start: byteStart, end: idx,
                                                     text: "\(read ? "Read" : "Write") " + DataFormat.hex.format(addr, bits: 7),
                                                     kind: .address, value: addr))
                        } else {
                            items.append(DecodedItem(start: byteStart, end: idx, text: c.format.format(v), kind: .data, value: v))
                        }
                    } else if bits.count == 9 {
                        let ack = !sda
                        items.append(DecodedItem(start: lastRise, end: lastRise, text: ack ? "ACK" : "NACK",
                                                 kind: ack ? .ack : .nack))
                        bits.removeAll()
                        isAddress = false
                    }
                }
                scl = newSCL
            }
        }
        return items
    }
}

// MARK: - SPI

public struct SPIConfig: Equatable, Codable {
    public var clk: Int = 3
    public var mosi: Int? = 4
    public var miso: Int? = 5
    public var cs: Int? = 6
    public var csActiveLow: Bool = true
    public var mode: Int = 0
    public var bitsPerWord: Int = 8
    public var msbFirst: Bool = true
    public var format: DataFormat = .hex
    public init() {}
}

public enum SPIDecoder {
    public static func decode(_ cap: LogicCapture, _ c: SPIConfig) -> [DecodedItem] {
        guard c.clk < 16, cap.count > 1 else { return [] }
        let cpol = c.mode == 2 || c.mode == 3
        let cpha = c.mode == 1 || c.mode == 3
        let sampleOnRising = cpol == cpha
        var items: [DecodedItem] = []
        let lines: [(Int, Int)] = [c.mosi, c.miso].enumerated().compactMap { k, ch in ch.map { (k, $0) } }
        func csActive(_ i: Int) -> Bool {
            guard let cs = c.cs else { return true }
            return cap.bit(cs, i) != c.csActiveLow
        }
        var words = Array(repeating: 0, count: 2)
        var nbits = 0
        var wordStart = 0
        var lastCSIndex = 0
        let csTransitions = c.cs.map { cap.transitions[$0] } ?? []
        var csPtr = 0
        for t in cap.transitions[c.clk] {
            // Reset the word whenever chip select changed since the previous clock edge.
            while csPtr < csTransitions.count && csTransitions[csPtr] <= t {
                lastCSIndex = csTransitions[csPtr]
                csPtr += 1
                if nbits > 0 {
                    items.append(DecodedItem(start: wordStart, end: lastCSIndex, text: "Incomplete (\(nbits) bits)", kind: .error))
                }
                nbits = 0
                words = [0, 0]
            }
            let rising = cap.bit(c.clk, t)
            guard rising == sampleOnRising, csActive(t) else { continue }
            // Sample data just before the edge (data is stable around the sampling edge).
            let si = max(0, t - 1)
            if nbits == 0 { wordStart = t }
            for (row, ch) in lines {
                let b = cap.bit(ch, si) ? 1 : 0
                if c.msbFirst { words[row] = (words[row] << 1) | b } else { words[row] |= b << nbits }
            }
            nbits += 1
            if nbits == c.bitsPerWord {
                var rowIndex = 0
                for (row, _) in lines {
                    items.append(DecodedItem(start: wordStart, end: t, text: c.format.format(words[row], bits: c.bitsPerWord),
                                             kind: .data, value: words[row], row: rowIndex))
                    rowIndex += 1
                }
                nbits = 0
                words = [0, 0]
            }
        }
        return items
    }
}
