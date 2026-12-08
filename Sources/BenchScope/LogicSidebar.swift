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
            .frame(maxHeight: S(520))
            .layoutPriority(1)
            decodedTable
        }
    }

    private var trigger: some View {
        SideSection(title: "Trigger") {
            Text(c.settings.trigger.isEnabled ? "Capture starts when every condition is true at once."
                 : "No trigger: capture starts immediately.")
                .font(.ui(10)).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: S(4)) {
                ForEach(0..<c.settings.channelCount, id: \.self) { ch in
                    HStack(spacing: 4) {
                        Text(c.settings.names[ch]).font(.ui(11)).lineLimit(1).frame(width: S(44), alignment: .leading)
                        MenuPicker(selection: $c.settings.trigger.conditions[ch],
                                   options: Array(LogicCondition.allCases), display: { $0.rawValue }) {
                            "\($0.rawValue)  \($0.label)"
                        }
                    }
                }
            }
            Row(label: "Pre-trigger") {
                Slider(value: $c.settings.preTrigger, in: 0...0.9)
                Text("\(Int(c.settings.preTrigger * 100)) %").font(.ui(11, design: .monospaced)).frame(width: S(40))
            }
            .disabled(!c.settings.trigger.isEnabled)
            Button("Clear trigger") { c.settings.trigger = LogicTrigger() }
                .controlSize(TextScale.small)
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
                    Text("\(c.decoded[d.id]?.count ?? 0)").font(.ui(10)).foregroundStyle(.secondary)
                    Button { editing = d } label: { Image(systemName: "slider.horizontal.3") }.buttonStyle(.borderless)
                    Button {
                        c.settings.decoders.removeAll { $0.id == d.id }
                        if selectedDecoder == d.id { selectedDecoder = nil }
                    } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                }
                .font(.ui(12))
            }
            ScaledMenu(title: "Add decoder") {
                Button("UART (serial)") { editing = DecoderEntry(config: .uart(UARTConfig())) }
                Button("I²C") { editing = DecoderEntry(config: .i2c(I2CConfig())) }
                Button("SPI") { editing = DecoderEntry(config: .spi(SPIConfig())) }
            }
        }
    }

    private var channels: some View {
        SideSection(title: "Channels") {
            DisclosureGroup("Names and visibility", isExpanded: $showNames) {
                ForEach(0..<c.settings.channelCount, id: \.self) { ch in
                    HStack {
                        Toggle("", isOn: Binding(get: { !c.settings.hidden[ch] }, set: { c.settings.hidden[ch] = !$0 }))
                            .labelsHidden()
                        Text("D\(ch)").font(.ui(11, design: .monospaced)).frame(width: S(30), alignment: .leading)
                        TextField("D\(ch)", text: $c.settings.names[ch]).textFieldStyle(.roundedBorder).controlSize(TextScale.small)
                    }
                }
            }
            .font(.ui(12))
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
                                Text(c.settings.names[ch]).frame(width: S(50), alignment: .leading)
                                Text(st.frequency.map { SI.format($0, unit: "Hz") } ?? "--").frame(width: S(90), alignment: .trailing)
                                Text(st.duty.map { String(format: "%.1f %%", $0 * 100) } ?? "--").frame(width: S(60), alignment: .trailing)
                            }
                            .font(.ui(11, design: .monospaced))
                        }
                    }
                }
            } else {
                Text("Capture something to see frequency and duty cycle per channel.")
                    .font(.ui(10)).foregroundStyle(.secondary)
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
                Text("Decoded data").font(.ui(11, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                Spacer()
                if items.count > 0 {
                    Button("Copy text") { copyText(items) }.controlSize(TextScale.small)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            List(shown) { it in
                HStack {
                    Text(SI.format((Double(it.start) - ref) / rate, unit: "s"))
                        .frame(width: S(80), alignment: .trailing).foregroundStyle(.secondary)
                    Circle().fill(Palette.decoderColors[it.kind] ?? .gray).frame(width: S(6), height: S(6))
                    Text(it.text)
                    Spacer()
                }
                .font(.ui(11, design: .monospaced))
                .contentShape(Rectangle())
                .onTapGesture { c.jump(to: it) }
            }
            .listStyle(.plain)
            if items.count > shown.count + items.filter({ $0.kind == .ack || $0.kind == .start || $0.kind == .stop }).count {
                Text("Showing the first 5000 rows. Export to CSV for all of them.").font(.ui(10)).foregroundStyle(.secondary)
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
        let names = c.settings.names
        return menu(title, binding, Array(0..<channelCount)) { "D\($0) · \(names[$0])" }
    }

    private func optionalChannelPicker(_ title: String, _ binding: Binding<Int?>) -> some View {
        let names = c.settings.names
        return menu(title, binding, [nil] + (0..<channelCount).map { Optional($0) }) { ch in
            ch.map { "D\($0) · \(names[$0])" } ?? "Not used"
        }
    }

    /// Labelled pop-up for the form, with text at the app text size.
    private func menu<T: Hashable>(_ title: String, _ binding: Binding<T>, _ options: [T],
                                   _ label: @escaping (T) -> String) -> some View {
        LabeledContent(title) { MenuPicker(selection: binding, options: options, label: label) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Decoder settings").font(.ui(17, weight: .semibold))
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
        .frame(width: S(440))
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
            menu("Baud rate", uart.baud,
                 UARTDecoder.standardBauds + (UARTDecoder.standardBauds.contains(uart.wrappedValue.baud) ? [] : [uart.wrappedValue.baud])) { "\($0)" }
            Button("Detect") {
                if let cap = c.capture, let b = UARTDecoder.guessBaud(cap, channel: uart.wrappedValue.channel) {
                    uart.wrappedValue.baud = b
                }
            }
            .disabled(c.capture == nil)
        }
        menu("Data bits", uart.dataBits, Array(5...9)) { "\($0)" }
        menu("Parity", uart.parity, Array(Parity.allCases)) { $0.rawValue }
        menu("Stop bits", uart.stopBits, [1.0, 1.5, 2.0]) { $0 == 1.5 ? "1.5" : "\(Int($0))" }
        Toggle("Inverted (idle low, e.g. RS-232 levels through a divider)", isOn: uart.inverted)
        menu("Show as", uart.format, Array(DataFormat.allCases)) { $0.rawValue }
    }

    @ViewBuilder private var i2cForm: some View {
        channelPicker("SCL (clock)", i2c.scl)
        channelPicker("SDA (data)", i2c.sda)
        menu("Show as", i2c.format, Array(DataFormat.allCases)) { $0.rawValue }
        Text("Sample at least 4× the bus clock: 400 kHz I²C needs 2 MS/s or more.")
            .font(.ui(11)).foregroundStyle(.secondary)
    }

    @ViewBuilder private var spiForm: some View {
        channelPicker("CLK", spi.clk)
        optionalChannelPicker("MOSI", spi.mosi)
        optionalChannelPicker("MISO", spi.miso)
        optionalChannelPicker("CS", spi.cs)
        Toggle("CS active low", isOn: spi.csActiveLow)
        menu("Mode", spi.mode, [0, 1, 2, 3]) { "\($0) (CPOL \($0 >> 1), CPHA \($0 & 1))" }
        menu("Word size", spi.bitsPerWord, [4, 8, 9, 10, 12, 16, 24, 32]) { "\($0) bits" }
        Toggle("MSB first", isOn: spi.msbFirst)
        menu("Show as", spi.format, Array(DataFormat.allCases)) { $0.rawValue }
    }
}
