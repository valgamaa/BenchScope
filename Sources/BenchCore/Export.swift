import Foundation

public enum Export {
    /// Value Change Dump, readable by PulseView, GTKWave and most HDL tools.
    public static func vcd(_ cap: LogicCapture, channelNames: [String]) -> String {
        let n = cap.channelCount
        var out = ""
        out.reserveCapacity(1 << 20)
        out += "$date \(ISO8601DateFormatter().string(from: Date())) $end\n"
        out += "$version BenchScope $end\n"
        out += "$comment Acquisition at \(SI.format(cap.sampleRate, unit: "Hz")) $end\n"
        out += "$timescale 1 ps $end\n"
        out += "$scope module logic $end\n"
        func ident(_ ch: Int) -> String { String(Character(UnicodeScalar(UInt8(33 + ch)))) }
        for ch in 0..<n {
            let name = (ch < channelNames.count && !channelNames[ch].isEmpty ? channelNames[ch] : "D\(ch)")
                .replacingOccurrences(of: " ", with: "_")
            out += "$var wire 1 \(ident(ch)) \(name) $end\n"
        }
        out += "$upscope $end\n$enddefinitions $end\n"
        guard cap.count > 0 else { return out }
        let psPerSample = 1e12 / cap.sampleRate
        out += "#0\n$dumpvars\n"
        for ch in 0..<n { out += (cap.bit(ch, 0) ? "1" : "0") + ident(ch) + "\n" }
        out += "$end\n"
        let mask = UInt16(truncatingIfNeeded: (1 << n) - 1)
        var prev = cap.samples[0] & mask
        for i in 1..<cap.count {
            let cur = cap.samples[i] & mask
            if cur == prev { continue }
            out += "#\(Int64((Double(i) * psPerSample).rounded()))\n"
            var x = cur ^ prev
            while x != 0 {
                let b = x.trailingZeroBitCount
                out += ((cur >> UInt16(b)) & 1 == 1 ? "1" : "0") + ident(b) + "\n"
                x &= x - 1
            }
            prev = cur
        }
        out += "#\(Int64((Double(cap.count) * psPerSample).rounded()))\n"
        return out
    }

    public static func decodedCSV(_ items: [DecodedItem], sampleRate: Double, decoder: String) -> String {
        var out = "decoder,start_s,end_s,row,kind,value,text\n"
        for it in items {
            let v = it.value.map(String.init) ?? ""
            let text = it.text.replacingOccurrences(of: "\"", with: "\"\"")
            out += "\(decoder),\(Double(it.start) / sampleRate),\(Double(it.end) / sampleRate),\(it.row),\(it.kind.rawValue),\(v),\"\(text)\"\n"
        }
        return out
    }

    public static func scopeCSV(_ frame: ScopeFrame, names: [String] = ["CH1", "CH2"]) -> String {
        let chans = frame.samples.enumerated().filter { !$0.element.isEmpty }
        var out = "time_s," + chans.map { names[$0.offset] + "_V" }.joined(separator: ",") + "\n"
        let n = chans.map { $0.element.count }.min() ?? 0
        let dt = 1 / frame.effectiveRate
        for i in 0..<n {
            out += String(format: "%.9g", (Double(i) - frame.xShift) * dt)
            for c in chans { out += String(format: ",%.5f", Double(c.element[i])) }
            out += "\n"
        }
        return out
    }
}
