import BenchCore
import SwiftUI

struct ScopeSidebar: View {
    @ObservedObject var c: ScopeController
    @Binding var showCalibration: Bool

    private var timebaseIndex: Int {
        ScopeSpec.timebases.firstIndex { abs($0 - c.settings.timebase) / $0 < 1e-6 } ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            horizontal
            trigger
            channel(0)
            channel(1)
            math
            display
            fft
            probeOutput
            calibration
        }
    }

    // MARK: Sections

    private var horizontal: some View {
        SideSection(title: "Horizontal") {
            Row(label: "Time/div") {
                Picker("", selection: $c.settings.timebase) {
                    ForEach(ScopeSpec.timebases, id: \.self) { tb in
                        Text("\(SI.format(tb, unit: "s"))").tag(tb)
                    }
                }
                .labelsHidden()
                Stepper("", onIncrement: { step(1) }, onDecrement: { step(-1) }).labelsHidden()
            }
            Text(c.plan.roll ? "Roll mode: the trace scrolls continuously, no trigger."
                 : "\(SI.format(c.plan.timeSpanDescription, unit: "s")) across the screen")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func step(_ d: Int) {
        let i = min(max(0, timebaseIndex + d), ScopeSpec.timebases.count - 1)
        c.settings.timebase = ScopeSpec.timebases[i]
    }

    private var trigger: some View {
        let src = c.settings.trigger.source
        let vpd = c.settings.channels[src].displayVoltsPerDiv
        return SideSection(title: "Trigger") {
            Picker("", selection: $c.settings.trigger.mode) {
                ForEach(TriggerMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            Row(label: "Source") {
                Picker("", selection: $c.settings.trigger.source) {
                    Text("CH1").tag(0)
                    Text("CH2").tag(1)
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            Row(label: "Slope") {
                Picker("", selection: $c.settings.trigger.slope) {
                    Text("↑").tag(TriggerSlope.rising)
                    Text("↓").tag(TriggerSlope.falling)
                    Text("↕").tag(TriggerSlope.either)
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            Row(label: "Level") {
                Slider(value: $c.settings.trigger.level,
                       in: (-4 - c.settings.channels[src].position) * vpd...(4 - c.settings.channels[src].position) * vpd)
                Text(SI.format(c.settings.trigger.level, unit: "V")).font(.system(size: 11, design: .monospaced))
                    .frame(width: 62, alignment: .trailing)
            }
            Row(label: "Position") {
                Slider(value: $c.settings.trigger.position, in: 0...1)
                Text("\(Int(c.settings.trigger.position * 100)) %").font(.system(size: 11, design: .monospaced))
                    .frame(width: 62, alignment: .trailing)
            }
            HStack {
                Button("Level to 50 %") { c.triggerTo50Percent() }
                Button("Centre") { c.settings.trigger.position = 0.5 }
            }
            .controlSize(.small)
            Text("Drag inside the screen or on the right edge to set the level. Drag the orange T to move the trigger point.")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }

    private func channel(_ ch: Int) -> some View {
        let cs = c.settings.channels[ch]
        return SideSection(title: "Channel \(ch + 1)", color: Palette.ch[ch]) {
            Toggle("Enabled", isOn: $c.settings.channels[ch].enabled)
            if cs.enabled {
                Row(label: "Volts/div") {
                    Picker("", selection: $c.settings.channels[ch].rangeIndex) {
                        ForEach(ScopeSpec.voltRanges) { r in
                            Text(SI.format(r.voltsPerDiv * cs.probe, unit: "V")).tag(r.index)
                        }
                    }
                    .labelsHidden()
                    Stepper("", onIncrement: {
                        c.settings.channels[ch].rangeIndex = min(7, cs.rangeIndex + 1)
                    }, onDecrement: {
                        c.settings.channels[ch].rangeIndex = max(0, cs.rangeIndex - 1)
                    }).labelsHidden()
                }
                Row(label: "Probe") {
                    Picker("", selection: $c.settings.channels[ch].probe) {
                        Text("×1").tag(1.0)
                        Text("×10").tag(10.0)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                Row(label: "Coupling") {
                    Picker("", selection: $c.settings.channels[ch].ac) {
                        Text("DC").tag(false)
                        Text("AC").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                Row(label: "Position") {
                    Slider(value: $c.settings.channels[ch].position, in: -4...4)
                    Button("0") { c.settings.channels[ch].position = 0 }.controlSize(.mini)
                }
                Toggle("Invert", isOn: $c.settings.channels[ch].inverted)
                if cs.ac {
                    Text("AC coupling only works with the AC/DC hardware modification. Without it the input stays DC.")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                if ch == 1 {
                    Text("Turning CH2 off doubles the maximum sample rate (30 MS/s).")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var math: some View {
        SideSection(title: "Math", color: Palette.math) {
            Picker("", selection: $c.settings.math) {
                ForEach(MathMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
        }
    }

    private var display: some View {
        SideSection(title: "Display") {
            Toggle("XY mode (CH1 → X, CH2 → Y)", isOn: $c.settings.xyMode)
            Toggle("Dots only", isOn: $c.settings.dots)
            Toggle("sin(x)/x interpolation", isOn: $c.settings.interpolate)
            Toggle("Persistence", isOn: $c.settings.persistence)
            Divider()
            Toggle("Time cursors", isOn: $c.settings.timeCursors)
            Toggle("Voltage cursors", isOn: $c.settings.voltCursors)
            if c.settings.voltCursors {
                Row(label: "Measure") {
                    Picker("", selection: $c.settings.cursorChannel) {
                        Text("CH1").tag(0)
                        Text("CH2").tag(1)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
            }
        }
    }

    private var fft: some View {
        SideSection(title: "Spectrum (FFT)", color: Palette.fft) {
            Toggle("Show spectrum", isOn: $c.settings.showFFT)
            if c.settings.showFFT {
                Row(label: "Source") {
                    Picker("", selection: $c.settings.fftSource) {
                        Text("CH1").tag(0)
                        Text("CH2").tag(1)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                Row(label: "Window") {
                    Picker("", selection: $c.settings.fftWindow) {
                        ForEach(WindowFunction.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                }
                Toggle("Logarithmic frequency axis", isOn: $c.settings.fftLogFrequency)
                Text("Use a longer time/div for finer frequency resolution; Flat top gives the most accurate amplitudes.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
    }

    private var probeOutput: some View {
        SideSection(title: "Probe calibration output") {
            Row(label: "Frequency") {
                Picker("", selection: $c.settings.calibrationFrequency) {
                    ForEach(ScopeSpec.calibrationFrequencies, id: \.self) { f in
                        Text(SI.format(f, unit: "Hz")).tag(f)
                    }
                }
                .labelsHidden()
            }
            Text("Square wave on the scope's CAL terminal. Use 1 kHz to adjust ×10 probe compensation.")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }

    private var calibration: some View {
        SideSection(title: "Calibration") {
            Button("Zero offset calibration…") { showCalibration = true }
            Button("Reset to values stored in the scope") { c.resetCalibrationToEEPROM() }
                .disabled(c.backend.isDemo)
            Text("Serial \(c.backend.serial)").font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}

extension AcquisitionPlan {
    var timeSpanDescription: Double { Double(screenSamples) / effectiveRate }
}

struct CalibrationSheet: View {
    @ObservedObject var c: ScopeController
    @Environment(\.dismiss) var dismiss
    @State var writeEEPROM = false
    @State var started = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Zero offset calibration").font(.title2.weight(.semibold))
            Text("The 6022's zero level drifts between ranges and units. This measures the ADC reading with no signal on every range and stores the corrections.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Label("Disconnect both probes, or short each probe tip to its ground clip.", systemImage: "1.circle")
                Label("Leave the scope powered for a few minutes first so it has warmed up.", systemImage: "2.circle")
                Label("The measurement steps through all 8 ranges and takes a few seconds.", systemImage: "3.circle")
            }
            Toggle("Also write the result to the scope's EEPROM (so other apps such as OpenHantek use it)", isOn: $writeEEPROM)
                .disabled(c.backend.isDemo)
            if let p = c.calibrationProgress {
                ProgressView(value: p) { Text("Measuring…") }
            }
            HStack {
                Spacer()
                Button(started && c.calibrationProgress == nil ? "Done" : "Cancel") { dismiss() }
                Button("Start") {
                    started = true
                    c.runZeroCalibration(writeToEEPROM: writeEEPROM)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(c.calibrationProgress != nil)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}
