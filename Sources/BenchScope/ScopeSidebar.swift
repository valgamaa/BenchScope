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
                MenuPicker(selection: $c.settings.timebase, options: ScopeSpec.timebases) { SI.format($0, unit: "s") }
                Stepper("", onIncrement: { step(1) }, onDecrement: { step(-1) }).labelsHidden()
            }
            Text(c.plan.roll ? "Roll mode: the trace scrolls continuously, no trigger."
                 : "\(SI.format(c.plan.timeSpanDescription, unit: "s")) across the screen")
                .font(.ui(11)).foregroundStyle(.secondary)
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
            SegPicker(selection: $c.settings.trigger.mode, TriggerMode.allCases.map { ($0, $0.rawValue) })
            Row(label: "Source") {
                SegPicker(selection: $c.settings.trigger.source, [(0, "CH1"), (1, "CH2")])
            }
            Row(label: "Slope") {
                SegPicker(selection: $c.settings.trigger.slope,
                          [(TriggerSlope.rising, "↑"), (.falling, "↓"), (.either, "↕")])
            }
            Row(label: "Level") {
                Slider(value: $c.settings.trigger.level,
                       in: (-4 - c.settings.channels[src].position) * vpd...(4 - c.settings.channels[src].position) * vpd)
                Text(SI.format(c.settings.trigger.level, unit: "V")).font(.ui(11, design: .monospaced))
                    .frame(width: S(62), alignment: .trailing)
            }
            Row(label: "Position") {
                Slider(value: $c.settings.trigger.position, in: 0...1)
                Text("\(Int(c.settings.trigger.position * 100)) %").font(.ui(11, design: .monospaced))
                    .frame(width: S(62), alignment: .trailing)
            }
            HStack {
                Button("Level to 50 %") { c.triggerTo50Percent() }
                Button("Centre") { c.settings.trigger.position = 0.5 }
            }
            .controlSize(TextScale.small)
            Text("Drag inside the screen or on the right edge to set the level. Drag the orange T to move the trigger point.")
                .font(.ui(10)).foregroundStyle(.secondary)
        }
    }

    private func channel(_ ch: Int) -> some View {
        let cs = c.settings.channels[ch]
        return SideSection(title: "Channel \(ch + 1)", color: Palette.ch[ch]) {
            Toggle("Enabled", isOn: $c.settings.channels[ch].enabled)
            if cs.enabled {
                Row(label: "Volts/div") {
                    MenuPicker(selection: $c.settings.channels[ch].rangeIndex,
                               options: ScopeSpec.voltRanges.map(\.index)) { i in
                        SI.format((ScopeSpec.voltRanges.first { $0.index == i }?.voltsPerDiv ?? 0) * cs.probe, unit: "V")
                    }
                    Stepper("", onIncrement: {
                        c.settings.channels[ch].rangeIndex = min(7, cs.rangeIndex + 1)
                    }, onDecrement: {
                        c.settings.channels[ch].rangeIndex = max(0, cs.rangeIndex - 1)
                    }).labelsHidden()
                }
                Row(label: "Probe") {
                    SegPicker(selection: $c.settings.channels[ch].probe, [(1.0, "×1"), (10.0, "×10")])
                }
                Row(label: "Coupling") {
                    SegPicker(selection: $c.settings.channels[ch].ac, [(false, "DC"), (true, "AC")])
                }
                Row(label: "Position") {
                    Slider(value: $c.settings.channels[ch].position, in: -4...4)
                    Button("0") { c.settings.channels[ch].position = 0 }.controlSize(TextScale.mini)
                }
                Toggle("Invert", isOn: $c.settings.channels[ch].inverted)
                if cs.ac {
                    Text("AC coupling only works with the AC/DC hardware modification. Without it the input stays DC.")
                        .font(.ui(10)).foregroundStyle(.secondary)
                }
                if ch == 1 {
                    Text("Turning CH2 off doubles the maximum sample rate (30 MS/s).")
                        .font(.ui(10)).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var math: some View {
        SideSection(title: "Math", color: Palette.math) {
            MenuPicker(selection: $c.settings.math, options: Array(MathMode.allCases)) { $0.rawValue }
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
                    SegPicker(selection: $c.settings.cursorChannel, [(0, "CH1"), (1, "CH2")])
                }
            }
        }
    }

    private var fft: some View {
        SideSection(title: "Spectrum (FFT)", color: Palette.fft) {
            Toggle("Show spectrum", isOn: $c.settings.showFFT)
            if c.settings.showFFT {
                Row(label: "Source") {
                    SegPicker(selection: $c.settings.fftSource, [(0, "CH1"), (1, "CH2")])
                }
                Row(label: "Window") {
                    MenuPicker(selection: $c.settings.fftWindow, options: Array(WindowFunction.allCases)) { $0.rawValue }
                }
                Toggle("Logarithmic frequency axis", isOn: $c.settings.fftLogFrequency)
                Text("Use a longer time/div for finer frequency resolution; Flat top gives the most accurate amplitudes.")
                    .font(.ui(10)).foregroundStyle(.secondary)
            }
        }
    }

    private var probeOutput: some View {
        SideSection(title: "Probe calibration output") {
            Row(label: "Frequency") {
                MenuPicker(selection: $c.settings.calibrationFrequency, options: ScopeSpec.calibrationFrequencies) {
                    SI.format($0, unit: "Hz")
                }
            }
            Text("Square wave on the scope's CAL terminal. Use 1 kHz to adjust ×10 probe compensation.")
                .font(.ui(10)).foregroundStyle(.secondary)
        }
    }

    private var calibration: some View {
        SideSection(title: "Calibration") {
            Button("Zero offset calibration…") { showCalibration = true }
            Button("Reset to values stored in the scope") { c.resetCalibrationToEEPROM() }
                .disabled(c.backend.isDemo)
            Text("Serial \(c.backend.serial)").font(.ui(10)).foregroundStyle(.secondary)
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
            Text("Zero offset calibration").font(.ui(17, weight: .semibold))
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
        .frame(width: S(520))
    }
}
