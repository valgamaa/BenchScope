import BenchCore
import Foundation
import SwiftUI

enum MathMode: String, CaseIterable, Codable, Identifiable {
    case off = "Off", sum = "CH1 + CH2", difference = "CH1 − CH2", product = "CH1 × CH2"
    var id: String { rawValue }
}

struct ChannelSettings: Codable, Equatable {
    var enabled = true
    var rangeIndex = 5
    var ac = false
    var probe: Double = 10
    /// Vertical position of the zero line in divisions from the centre.
    var position: Double = 0
    var inverted = false

    var range: VoltRange { ScopeSpec.voltRanges[rangeIndex] }
    /// Volts per division at the probe tip.
    var displayVoltsPerDiv: Double { range.voltsPerDiv * probe }
}

struct ScopeSettings: Codable, Equatable {
    var channels = [ChannelSettings(position: 1.5), ChannelSettings(position: -2.5)]
    var timebase: Double = 500e-6
    var trigger = TriggerSettings()
    var calibrationFrequency: Double = 1000
    var math: MathMode = .off
    var xyMode = false
    var showFFT = false
    var fftSource = 0
    var fftWindow: WindowFunction = .hann
    var fftLogFrequency = false
    var dots = false
    var interpolate = true
    var persistence = false
    var timeCursors = false
    var voltCursors = false
    var cursorChannel = 0
    var cursorT: [Double] = [0.3, 0.7]
    var cursorV: [Double] = [1.5, -1.5]

    static let storageKey = "scopeSettings.v1"

    static func load() -> ScopeSettings {
        guard let d = UserDefaults.standard.data(forKey: storageKey),
              let s = try? JSONDecoder().decode(ScopeSettings.self, from: d) else { return ScopeSettings() }
        return s
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.storageKey) }
    }
}

@MainActor
final class ScopeController: ObservableObject {
    @Published var settings: ScopeSettings { didSet { settingsChanged(oldValue) } }
    @Published var running = true { didSet { if running != oldValue { pushConfig() } } }
    @Published private(set) var frame: ScopeFrame?
    @Published private(set) var history: [ScopeFrame] = []
    @Published private(set) var measurements: [WaveMeasurements?] = [nil, nil]
    @Published private(set) var spectrum: Spectrum?
    @Published private(set) var status = "Starting"
    @Published private(set) var calibration: ScopeCalibration
    @Published var calibrationProgress: Double? = nil
    @Published var message: String?

    let backend: ScopeBackend
    private let engine: ScopeEngine
    var onFatalError: ((String) -> Void)?

    init(backend: ScopeBackend) {
        self.backend = backend
        let s = ScopeSettings.load()
        settings = s
        let cal = Self.loadCalibration(serial: backend.serial) ?? backend.readCalibration() ?? ScopeCalibration()
        calibration = cal
        engine = ScopeEngine(backend: backend, config: Self.makeConfig(s, running: true), calibration: cal)
        engine.onOutput = { [weak self] o in Task { @MainActor in self?.receive(o) } }
        engine.onStatus = { [weak self] s in Task { @MainActor in self?.status = s } }
        engine.onStoppedBySingle = { [weak self] in Task { @MainActor in self?.running = false } }
        engine.onFatalError = { [weak self] e in Task { @MainActor in self?.onFatalError?(e) } }
        engine.start()
    }

    func shutdown() { engine.shutdown() }

    var plan: AcquisitionPlan { Self.plan(for: settings) }

    static func plan(for s: ScopeSettings) -> AcquisitionPlan {
        let nch = s.channels[1].enabled ? 2 : 1
        return ScopeSpec.plan(timebase: s.timebase, channels: nch)
    }

    static func makeConfig(_ s: ScopeSettings, running: Bool) -> ScopeEngineConfig {
        var trig = s.trigger
        // Hysteresis: 0.1 division of the trigger source.
        trig.hysteresis = 0.1 * s.channels[min(trig.source, 1)].displayVoltsPerDiv
        if !s.channels[trig.source].enabled {
            trig.source = s.channels[0].enabled ? 0 : 1
        }
        return ScopeEngineConfig(
            running: running && (s.channels[0].enabled || s.channels[1].enabled),
            plan: plan(for: s),
            enabled: s.channels.map { $0.enabled },
            ranges: s.channels.map { $0.range },
            ac: s.channels.map { $0.ac },
            probe: s.channels.map { $0.probe },
            inverted: s.channels.map { $0.inverted },
            trigger: trig,
            calibrationFrequency: s.calibrationFrequency,
            fftEnabled: s.showFFT,
            fftSource: s.fftSource,
            fftWindow: s.fftWindow)
    }

    private func settingsChanged(_ old: ScopeSettings) {
        if old.timebase != settings.timebase || old.channels.map({ $0.rangeIndex }) != settings.channels.map({ $0.rangeIndex })
            || old.channels.map({ $0.enabled }) != settings.channels.map({ $0.enabled }) {
            history.removeAll()
        }
        settings.save()
        pushConfig()
    }

    private func pushConfig() {
        engine.update(Self.makeConfig(settings, running: running))
        if running && status == "Stopped" { status = "Starting" }
    }

    private func receive(_ o: ScopeEngineOutput) {
        if settings.persistence && !o.frame.roll {
            if let f = frame { history.append(f) }
            if history.count > 12 { history.removeFirst(history.count - 12) }
        } else if !history.isEmpty {
            history.removeAll()
        }
        frame = o.frame
        measurements = o.measurements
        spectrum = o.spectrum
        status = o.status
    }

    func single() {
        settings.trigger.mode = .single
        running = true
    }

    func toggleRun() { running.toggle() }

    /// Sets the trigger level to the middle of the source signal.
    func triggerTo50Percent() {
        let src = settings.trigger.source
        guard let m = measurements[src] else { return }
        settings.trigger.level = (m.max + m.min) / 2
    }

    /// Picks V/div and timebase so that the signals fill the screen.
    func autoset() {
        guard let f = frame else { return }
        var s = settings
        for ch in 0..<2 where s.channels[ch].enabled {
            guard let m = measurements[ch], f.samples[ch].count > 0 else { continue }
            let probe = s.channels[ch].probe
            let span = max(m.peakToPeak, 0.01 * probe)
            // Want the signal to cover ~5 divisions.
            let target = span / 5 / probe
            let idx = ScopeSpec.voltRanges.firstIndex { $0.voltsPerDiv >= target } ?? ScopeSpec.voltRanges.count - 1
            s.channels[ch].rangeIndex = idx
            s.channels[ch].position = -((m.max + m.min) / 2) / (ScopeSpec.voltRanges[idx].voltsPerDiv * probe)
                + (s.channels[0].enabled && s.channels[1].enabled ? (ch == 0 ? 2 : -2) : 0)
            s.channels[ch].position = max(-4, min(4, s.channels[ch].position))
        }
        let src = s.channels[s.trigger.source].enabled ? s.trigger.source : (s.channels[0].enabled ? 0 : 1)
        if let m = measurements[src] {
            s.trigger.source = src
            s.trigger.level = (m.max + m.min) / 2
            s.trigger.mode = .auto
            if let f = m.frequency, f > 0 {
                // About three periods on screen.
                let wanted = 3 / f / Double(ScopeSpec.divisionsX)
                s.timebase = ScopeSpec.timebases.first { $0 >= wanted } ?? s.timebase
            }
        }
        settings = s
        running = true
    }

    // MARK: Calibration

    private static func calibrationKey(_ serial: String) -> String { "calibration.\(serial)" }

    static func loadCalibration(serial: String) -> ScopeCalibration? {
        guard let d = UserDefaults.standard.data(forKey: calibrationKey(serial)) else { return nil }
        return try? JSONDecoder().decode(ScopeCalibration.self, from: d)
    }

    func saveCalibration(_ cal: ScopeCalibration) {
        if let d = try? JSONEncoder().encode(cal) {
            UserDefaults.standard.set(d, forKey: Self.calibrationKey(backend.serial))
        }
        calibration = cal
        engine.setCalibration(cal)
    }

    func resetCalibrationToEEPROM() {
        UserDefaults.standard.removeObject(forKey: Self.calibrationKey(backend.serial))
        let cal = backend.readCalibration() ?? ScopeCalibration()
        calibration = cal
        engine.setCalibration(cal)
        message = "Calibration reset to the values stored in the scope."
    }

    func runZeroCalibration(writeToEEPROM: Bool) {
        calibrationProgress = 0
        engine.enqueue(Self.zeroCalibrationJob(engine: engine, backend: backend, base: calibration,
                                               writeToEEPROM: writeToEEPROM,
                                               progress: { [weak self] p in self?.calibrationProgress = p },
                                               done: { [weak self] result in
                                                   guard let self else { return }
                                                   self.calibrationProgress = nil
                                                   switch result {
                                                   case .success(let (cal, wrote)):
                                                       self.saveCalibration(cal)
                                                       self.message = wrote
                                                           ? "Zero offsets measured and written to the scope's EEPROM."
                                                           : "Zero offsets measured and saved on this Mac."
                                                   case .failure(let error):
                                                       self.message = "Calibration failed: \(error)"
                                                   }
                                               }))
    }

    /// Runs on the engine thread; reports back on the main actor.
    nonisolated private static func zeroCalibrationJob(
        engine: ScopeEngine, backend: ScopeBackend, base: ScopeCalibration, writeToEEPROM: Bool,
        progress: @escaping @MainActor (Double) -> Void,
        done: @escaping @MainActor (Result<(ScopeCalibration, Bool), Error>) -> Void
    ) -> () -> Void {
        return {
            let result: Result<(ScopeCalibration, Bool), Error>
            do {
                let cal = try engine.measureZeroOffsets(base: base) { p in
                    Task { @MainActor in progress(p) }
                }
                var wrote = false
                if writeToEEPROM && !backend.isDemo {
                    try backend.writeCalibration(cal)
                    wrote = true
                }
                result = .success((cal, wrote))
            } catch {
                result = .failure(error)
            }
            Task { @MainActor in done(result) }
        }
    }

    // MARK: Derived data for drawing

    /// Math trace in volts, using CH1's sample grid.
    func mathSamples(_ f: ScopeFrame) -> [Float] {
        guard settings.math != .off, f.samples[0].count > 0, f.samples[1].count > 0 else { return [] }
        let n = min(f.samples[0].count, f.samples[1].count)
        let a = f.samples[0], b = f.samples[1]
        switch settings.math {
        case .off: return []
        case .sum: return (0..<n).map { a[$0] + b[$0] }
        case .difference: return (0..<n).map { a[$0] - b[$0] }
        case .product: return (0..<n).map { a[$0] * b[$0] }
        }
    }

    var mathVoltsPerDiv: Double {
        switch settings.math {
        case .product: return settings.channels[0].displayVoltsPerDiv * settings.channels[1].displayVoltsPerDiv
        default: return settings.channels[0].displayVoltsPerDiv
        }
    }

    func exportCSV() -> String? {
        guard let f = frame else { return nil }
        return Export.scopeCSV(f)
    }
}
