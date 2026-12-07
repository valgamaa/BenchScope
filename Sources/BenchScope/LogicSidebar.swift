import AppKit
import BenchCore
import SwiftUI

struct LogicSidebar: View {
    @ObservedObject var c: LogicController
    @Binding var editing: DecoderEntry?
    @Binding var selectedDecoder: UUID?
    @State var showNames = false

    var body: some View {
        VStack(spacing: 10) {
            ScrollView {
                VStack(spacing: 10) {
                    trigger
                    decoders
                    channels
                    measure
                }
                .padding(10)
            }
            .frame(maxHeight: 520)
            decodedTable
        }
    }

    private var trigger: some View {
        SideSection(title: "Trigger") {
            Text(c.settings.trigger.isEnabled ? "Capture starts when every condition is true at once."
                 : "No trigger: capture starts immediately.")
                .font(.system(size: 10)).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 4) {
                ForEach(0..<c.settings.channelCount, id: \.self) { ch in
                    HStack(spacing: 4) {
                        Text(c.settings.names[ch]).font(.system(size: 11)).lineLimit(1).frame(width: 44, alignment: .leading)
                        Picker("", selection: $c.settings.trigger.conditions[ch]) {
                            ForEach(LogicCondition.allCases) { cond in
                                Text("\(cond.rawValue)  \(cond.label)").tag(cond)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                    }
                }
            }
            Row(label: "Pre-trigger") {
                Slider(value: $c.settings.preTrigger, in: 0...0.9)
                Text("\(Int(c.settings.preTrigger * 100)) %").font(.system(size: 11, design: .monospaced)).frame(width: 40)
            }
            .disabled(!c.settings.trigger.isEnabled)
            Button("Clear trigger") { c.settings.trigger = LogicTrigger() }
                .controlSize(.small)
                .disabled(!c.settings.trigger.isEnabled)
        }
        .disabled(c.isBusy)
    }

    private var decoders: some View {
        SideSection(title: "Protocol decoders") {
            ForEach(c.settings.decoders) { d in
                HStack {
                    Button {
                        selectedDecoder = d.id
                    } label: {
                        HStack {
                            Image(systemName: selectedDecoder == d.id ? "largecircle.fill.circle" : "circle")
                            Text(d.config.name).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Text("\(c.decoded[d.id]?.count ?? 0)").font(.system(size: 10)).foregroundStyle(.secondary)
                    Button { editing = d } label: { Image(systemName: "slider.horizontal.3") }.buttonStyle(.borderless)
                    Button {
                        c.settings.decoders.removeAll { $0.id == d.id }
                        if selectedDecoder == d.id { selectedDecoder = nil }
                    } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                }
                .font(.system(size: 12))
            }
            Menu("Add decoder") {
                Button("UART (serial)") { editing = DecoderEntry(config: .uart(UARTConfig())) }
                Button("I²C") { editing = DecoderEntry(config: .i2c(I2CConfig())) }
                Button("SPI") { editing = DecoderEntry(config: .spi(SPIConfig())) }
            }
            .frame(maxWidth: 160)
        }
    }

    private var channels: some View {
        SideSection(title: "Channels") {
            DisclosureGroup("Names and visibility", isExpanded: $showNames) {
                ForEach(0..<c.settings.channelCount, id: \.self) { ch in
                    HStack {
                        Toggle("", isOn: Binding(get: { !c.settings.hidden[ch] }, set: { c.settings.hidden[ch] = !$0 }))
                            .labelsHidden()
                        Text("D\(ch)").font(.system(size: 11, design: .monospaced)).frame(width: 30, alignment: .leading)
                        TextField("D\(ch)", text: $c.settings.names[ch]).textFieldStyle(.roundedBorder).controlSize(.small)
                    }
                }
            }
            .font(.system(size: 12))
        }
    }

    /// Frequency and duty of each channel over the visible window.
    private var measure: some View {
        SideSection(title: "Visible window") {
            if let cap = c.capture {
                let lo = max(0, Int(c.viewStart)), hi = min(cap.count, Int(c.viewStart + c.viewSpan))
                if lo < hi {
                    ForEach((0..<cap.channelCount).filter { !c.settings.hidden[$0] }, id: \.self) { ch in
                        let st = cap.edgeStats(ch, in: lo..<hi)
                        if st.frequency != nil || st.duty != nil {
                            HStack {
                                Text(c.settings.names[ch]).frame(width: 50, alignment: .leading)
                                Text(st.frequency.map { SI.format($0, unit: "Hz") } ?? "--").frame(width: 90, alignment: .trailing)
                                Text(st.duty.map { String(format: "%.1f %%", $0 * 100) } ?? "--").frame(width: 60, alignment: .trailing)
                            }
                            .font(.system(size: 11, design: .monospaced))
                        }
                    }
                }
            } else {
                Text("Capture something to see frequency and duty cycle per channel.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
    }

    private var decodedTable: some View {
        let id = selectedDecoder ?? c.settings.decoders.first?.id
        let items = id.flatMap { c.decoded[$0] } ?? []
        let rate = c.capture?.sampleRate ?? 1
        let ref = Double(c.capture?.triggerIndex ?? 0)
        let shown = Array(items.filter { $0.kind != .ack && $0.kind != .start && $0.kind != .stop }.prefix(5000))
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Decoded data").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                Spacer()
                if items.count > 0 {
                    Button("Copy text") { copyText(items) }.controlSize(.small)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            List(shown) { it in
                HStack {
                    Text(SI.format((Double(it.start) - ref) / rate, unit: "s"))
                        .frame(width: 80, alignment: .trailing).foregroundStyle(.secondary)
                    Circle().fill(Palette.decoderColors[it.kind] ?? .gray).frame(width: 6, height: 6)
                    Text(it.text)
                    Spacer()
                }
                .font(.system(size: 11, design: .monospaced))
                .contentShape(Rectangle())
                .onTapGesture { c.jump(to: it) }
            }
            .listStyle(.plain)
            if items.count > shown.count + items.filter({ $0.kind == .ack || $0.kind == .start || $0.kind == .stop }).count {
                Text("Showing the first 5000 rows. Export to CSV for all of them.").font(.system(size: 10)).foregroundStyle(.secondary)
                    .padding(6)
            }
        }
    }

    private func copyText(_ items: [DecodedItem]) {
        // ASCII for byte streams (UART), hex list otherwise.
        let bytes = items.filter { $0.kind == .data }.compactMap { $0.value }
        let ascii = bytes.allSatisfy { ($0 >= 32 && $0 < 127) || $0 == 10 || $0 == 13 || $0 == 9 }
        let text = ascii ? String(decoding: bytes.map { UInt8(truncatingIfNeeded: $0) }, as: UTF8.self)
            : bytes.map { DataFormat.hex.format($0) }.joined(separator: " ")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

struct DecoderEditor: View {
    @ObservedObject var c: LogicController
    @State var entry: DecoderEntry
    let done: (DecoderEntry?) -> Void

    init(c: LogicController, entry: DecoderEntry, done: @escaping (DecoderEntry?) -> Void) {
        self.c = c
        self._entry = State(initialValue: entry)
        self.done = done
    }

    private var channelCount: Int { c.settings.channelCount }

    private func channelPicker(_ title: String, _ binding: Binding<Int>) -> some View {
        Picker(title, selection: binding) {
            ForEach(0..<channelCount, id: \.self) { Text("D\($0) · \(c.settings.names[$0])").tag($0) }
        }
    }

    private func optionalChannelPicker(_ title: String, _ binding: Binding<Int?>) -> some View {
        Picker(title, selection: binding) {
            Text("Not used").tag(Int?.none)
            ForEach(0..<channelCount, id: \.self) { Text("D\($0) · \(c.settings.names[$0])").tag(Int?.some($0)) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Decoder settings").font(.title2.weight(.semibold))
            Form {
                switch entry.config {
                case .uart:
                    uartForm
                case .i2c:
                    i2cForm
                case .spi:
                    spiForm
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Save") { done(entry) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private var uart: Binding<UARTConfig> {
        Binding(get: { if case .uart(let u) = entry.config { return u }; return UARTConfig() },
                set: { entry.config = .uart($0) })
    }
    private var i2c: Binding<I2CConfig> {
        Binding(get: { if case .i2c(let v) = entry.config { return v }; return I2CConfig() },
                set: { entry.config = .i2c($0) })
    }
    private var spi: Binding<SPIConfig> {
        Binding(get: { if case .spi(let v) = entry.config { return v }; return SPIConfig() },
                set: { entry.config = .spi($0) })
    }

    @ViewBuilder private var uartForm: some View {
        channelPicker("Channel", uart.channel)
        HStack {
            Picker("Baud rate", selection: uart.baud) {
                ForEach(UARTDecoder.standardBauds, id: \.self) { Text("\($0)").tag($0) }
                if !UARTDecoder.standardBauds.contains(uart.wrappedValue.baud) {
                    Text("\(uart.wrappedValue.baud)").tag(uart.wrappedValue.baud)
                }
            }
            Button("Detect") {
                if let cap = c.capture, let b = UARTDecoder.guessBaud(cap, channel: uart.wrappedValue.channel) {
                    uart.wrappedValue.baud = b
                }
            }
            .disabled(c.capture == nil)
        }
        Picker("Data bits", selection: uart.dataBits) { ForEach(5...9, id: \.self) { Text("\($0)").tag($0) } }
        Picker("Parity", selection: uart.parity) { ForEach(Parity.allCases) { Text($0.rawValue).tag($0) } }
        Picker("Stop bits", selection: uart.stopBits) {
            Text("1").tag(1.0); Text("1.5").tag(1.5); Text("2").tag(2.0)
        }
        Toggle("Inverted (idle low, e.g. RS-232 levels through a divider)", isOn: uart.inverted)
        Picker("Show as", selection: uart.format) { ForEach(DataFormat.allCases) { Text($0.rawValue).tag($0) } }
    }

    @ViewBuilder private var i2cForm: some View {
        channelPicker("SCL (clock)", i2c.scl)
        channelPicker("SDA (data)", i2c.sda)
        Picker("Show as", selection: i2c.format) { ForEach(DataFormat.allCases) { Text($0.rawValue).tag($0) } }
        Text("Sample at least 4× the bus clock: 400 kHz I²C needs 2 MS/s or more.")
            .font(.system(size: 11)).foregroundStyle(.secondary)
    }

    @ViewBuilder private var spiForm: some View {
        channelPicker("CLK", spi.clk)
        optionalChannelPicker("MOSI", spi.mosi)
        optionalChannelPicker("MISO", spi.miso)
        optionalChannelPicker("CS", spi.cs)
        Toggle("CS active low", isOn: spi.csActiveLow)
        Picker("Mode", selection: spi.mode) {
            Text("0 (CPOL 0, CPHA 0)").tag(0)
            Text("1 (CPOL 0, CPHA 1)").tag(1)
            Text("2 (CPOL 1, CPHA 0)").tag(2)
            Text("3 (CPOL 1, CPHA 1)").tag(3)
        }
        Picker("Word size", selection: spi.bitsPerWord) { ForEach([4, 8, 9, 10, 12, 16, 24, 32], id: \.self) { Text("\($0) bits").tag($0) } }
        Toggle("MSB first", isOn: spi.msbFirst)
        Picker("Show as", selection: spi.format) { ForEach(DataFormat.allCases) { Text($0.rawValue).tag($0) } }
    }
}
