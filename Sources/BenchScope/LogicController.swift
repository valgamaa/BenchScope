import BenchCore
import BenchUSB
import Foundation
import SwiftUI

struct DecoderEntry: Codable, Equatable, Identifiable {
    var id = UUID()
    var config: DecoderConfig
}

struct LogicSettings: Codable, Equatable {
    var sixteenChannels = true
    var sampleRate: Double = 4e6
    var captureLength = 1_000_000
    var trigger = LogicTrigger()
    var preTrigger: Double = 0.1
    var names: [String] = (0..<16).map { "D\($0)" }
    var hidden: [Bool] = Array(repeating: false, count: 16)
    var decoders: [DecoderEntry] = []
    var repeatCapture = false

    var channelCount: Int { sixteenChannels ? 16 : 8 }

    static let storageKey = "logicSettings.v1"
    static func load() -> LogicSettings {
        guard let d = UserDefaults.standard.data(forKey: storageKey),
              let s = try? JSONDecoder().decode(LogicSettings.self, from: d) else { return LogicSettings() }
        return s
    }
    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.storageKey) }
    }
}

@MainActor
final class LogicController: ObservableObject {
    enum State: Equatable {
        case idle
        case waitingForTrigger
        case capturing(Double)
        case processing
    }

    @Published var settings: LogicSettings { didSet { settings.save(); if oldValue.decoders != settings.decoders { redecode() } } }
    @Published private(set) var capture: LogicCapture?
    @Published private(set) var decoded: [UUID: [DecodedItem]] = [:]
    @Published private(set) var state: State = .idle
    @Published var viewStart: Double = 0
    @Published var viewSpan: Double = 1000
    @Published var cursorA: Double?
    @Published var cursorB: Double?
    @Published var message: String?

    let backend: LogicBackend
    private var stream: AcquisitionStream?
    private var acquirer: LogicAcquirer?
    private let acqLock = NSLock()
    private var progressTimer: Timer?
    private var cancelled = false

    init(backend: LogicBackend) {
        self.backend = backend
        settings = LogicSettings.load()
        if settings.sampleRate > LogicSpec.maxRate(channels: settings.channelCount) {
            settings.sampleRate = LogicSpec.maxRate(channels: settings.channelCount)
        }
        if backend.isDemo { run() }
    }

    func shutdown() { stop() }

    var isBusy: Bool { state != .idle }

    func run() {
        guard state == .idle else { return }
        let s = settings
        let rate = min(s.sampleRate, LogicSpec.maxRate(channels: s.channelCount))
        let wide = s.sixteenChannels
        let acq = LogicAcquirer(wide: wide, totalSamples: s.captureLength, preTriggerFraction: s.preTrigger,
                                trigger: s.trigger.isEnabled ? s.trigger : nil)
        acquirer = acq
        cancelled = false
        state = s.trigger.isEnabled ? .waitingForTrigger : .capturing(0)
        let bps = rate * (wide ? 2 : 1)
        let lock = acqLock
        let channels = s.channelCount
        let st = backend.makeStream(transferSize: min(512 * 1024, max(4096, Int(bps / 50))),
                                    handler: Self.feedHandler(acq: acq, lock: lock),
                                    onEnd: Self.endHandler { [weak self] error in
                                        self?.finish(error: error, rate: rate, channels: channels)
                                    })
        stream = st
        do {
            try st.start()
            try backend.start(sampleRate: rate, wide: wide)
        } catch {
            st.stop()
            message = "Could not start capture: \(error)"
        }
        progressTimer?.invalidate()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateProgress() }
        }
    }

    /// Built outside the main actor: these run on the USB event thread.
    nonisolated private static func feedHandler(acq: LogicAcquirer, lock: NSLock) -> BulkStream.Handler {
        return { buf in
            lock.lock()
            let done = acq.feed(buf)
            lock.unlock()
            return !done
        }
    }

    nonisolated private static func endHandler(_ onMain: @escaping @MainActor (Error?) -> Void) -> BulkStream.EndHandler {
        return { error in
            Task { @MainActor in onMain(error) }
        }
    }

    private func updateProgress() {
        guard let acq = acquirer else { return }
        acqLock.lock()
        let triggered = acq.triggered
        let p = acq.progress
        acqLock.unlock()
        switch state {
        case .waitingForTrigger, .capturing:
            state = triggered ? .capturing(p) : .waitingForTrigger
        default: break
        }
    }

    /// Stops a running capture and keeps whatever was collected.
    func stop() {
        cancelled = true
        settings.repeatCapture = false
        stream?.stop()
    }

    private func finish(error: Error?, rate: Double, channels: Int) {
        progressTimer?.invalidate()
        progressTimer = nil
        stream = nil
        guard let acq = acquirer else { state = .idle; return }
        acquirer = nil
        if let error { message = "Capture ended with an error: \(error)" }
        state = .processing
        let decoders = settings.decoders
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let cap = acq.capture(sampleRate: rate, channelCount: channels)
            var results: [UUID: [DecodedItem]] = [:]
            for d in decoders { results[d.id] = d.config.decode(cap) }
            Task { @MainActor in
                guard let self else { return }
                let keepView = self.capture != nil && self.capture!.count == cap.count && self.settings.repeatCapture
                self.capture = cap.count > 0 ? cap : self.capture
                self.decoded = results
                self.state = .idle
                if !keepView { self.zoomToFit() }
                if cap.count == 0 { self.message = "No samples captured." }
                if self.settings.repeatCapture && !self.cancelled && error == nil {
                    self.run()
                }
            }
        }
    }

    func redecode() {
        guard let cap = capture else { decoded = [:]; return }
        let decoders = settings.decoders
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var results: [UUID: [DecodedItem]] = [:]
            for d in decoders { results[d.id] = d.config.decode(cap) }
            Task { @MainActor in self?.decoded = results }
        }
    }

    // MARK: View

    func zoomToFit() {
        guard let c = capture else { return }
        viewStart = 0
        viewSpan = Double(max(c.count, 10))
    }

    func zoom(by factor: Double, around anchor: Double? = nil) {
        guard let c = capture else { return }
        let center = anchor ?? (viewStart + viewSpan / 2)
        let rel = (center - viewStart) / viewSpan
        let newSpan = min(Double(c.count) * 1.2, max(10, viewSpan / factor))
        viewStart = center - rel * newSpan
        viewSpan = newSpan
        clampView()
    }

    func pan(bySamples d: Double) {
        viewStart += d
        clampView()
    }

    func clampView() {
        guard let c = capture else { return }
        let maxStart = Double(c.count) - viewSpan * 0.1
        viewStart = min(max(viewStart, -viewSpan * 0.9), maxStart)
    }

    func jump(to item: DecodedItem) {
        let mid = Double(item.start + item.end) / 2
        let span = max(viewSpan > Double(item.end - item.start) * 40 ? Double(item.end - item.start) * 8 : viewSpan, 50)
        viewSpan = span
        viewStart = mid - span / 2
        clampView()
    }

    // MARK: Export

    func exportVCD() -> String? {
        guard let c = capture else { return nil }
        return Export.vcd(c, channelNames: settings.names)
    }

    func exportDecodedCSV() -> String? {
        guard let c = capture else { return nil }
        var out = ""
        for d in settings.decoders {
            let csv = Export.decodedCSV(decoded[d.id] ?? [], sampleRate: c.sampleRate, decoder: d.config.name)
            out += out.isEmpty ? csv : String(csv.drop(while: { $0 != "\n" }).dropFirst())
        }
        return out
    }
}
