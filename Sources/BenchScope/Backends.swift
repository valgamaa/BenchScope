import BenchCore
import BenchUSB
import Foundation

/// Something that delivers raw sample bytes until stopped.
protocol AcquisitionStream: AnyObject {
    func start() throws
    func stop()
}

extension BulkStream: AcquisitionStream {}

// MARK: - Oscilloscope backends

protocol ScopeBackend: AnyObject {
    var name: String { get }
    var serial: String { get }
    var isDemo: Bool { get }
    func apply(ranges: [VoltRange], rate: RawRate, channels: Int, ac: [Bool]) throws
    func setCalibrationFrequency(_ hz: Double) throws
    func startSampling() throws
    func stopSampling() throws
    func makeStream(transferSize: Int, handler: @escaping BulkStream.Handler,
                    onEnd: @escaping BulkStream.EndHandler) -> AcquisitionStream
    func readCalibration() -> ScopeCalibration?
    func writeCalibration(_ cal: ScopeCalibration) throws
}

final class HardwareScopeBackend: ScopeBackend {
    let scope: Hantek6022Scope
    init(_ scope: Hantek6022Scope) { self.scope = scope }
    var name: String { String(format: "Hantek 6022BL · firmware %X.%02X", scope.firmwareVersion >> 8, scope.firmwareVersion & 0xFF) }
    var serial: String { scope.serial }
    var isDemo: Bool { false }

    func apply(ranges: [VoltRange], rate: RawRate, channels: Int, ac: [Bool]) throws {
        try scope.setChannelCount(channels)
        for (i, r) in ranges.enumerated() { try scope.setGain(channel: i, hwGain: r.hwGain) }
        try scope.setSampleRate(id: rate.id)
        try scope.setCoupling(ac: ac)
    }

    func setCalibrationFrequency(_ hz: Double) throws { try scope.setCalibrationFrequency(hz) }
    func startSampling() throws { try scope.startSampling() }
    func stopSampling() throws { try scope.stopSampling() }

    func makeStream(transferSize: Int, handler: @escaping BulkStream.Handler,
                    onEnd: @escaping BulkStream.EndHandler) -> AcquisitionStream {
        scope.makeStream(transferSize: transferSize, handler: handler, onEnd: onEnd)
    }

    func readCalibration() -> ScopeCalibration? { try? scope.readCalibration() }
    func writeCalibration(_ cal: ScopeCalibration) throws { try scope.writeCalibration(cal) }
}

/// Paced generator that behaves like the USB stream.
final class DemoStream: AcquisitionStream {
    private let queue = DispatchQueue(label: "BenchScope.demo-stream")
    private var timer: DispatchSourceTimer?
    private let produce: (Int) -> [UInt8]
    private let bytesPerSecond: Double
    private let handler: BulkStream.Handler
    private let onEnd: BulkStream.EndHandler
    private var stopped = false
    private var last = Date()

    init(bytesPerSecond: Double, produce: @escaping (Int) -> [UInt8], handler: @escaping BulkStream.Handler,
         onEnd: @escaping BulkStream.EndHandler) {
        self.bytesPerSecond = bytesPerSecond
        self.produce = produce
        self.handler = handler
        self.onEnd = onEnd
    }

    func start() throws {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(10))
        last = Date()
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    private func tick() {
        guard !stopped else { return }
        let now = Date()
        let dt = min(0.05, now.timeIntervalSince(last))
        last = now
        // Pace in real time, but never generate more than ~400 kB per tick to keep the demo light.
        let bytes = max(512, min(400_000, Int(bytesPerSecond * max(dt, 0.01))))
        let data = produce(bytes)
        let keep = data.withUnsafeBytes { handler($0) }
        if !keep { finish() }
    }

    func stop() { queue.async { self.finish() } }

    private func finish() {
        guard !stopped else { return }
        stopped = true
        timer?.cancel()
        timer = nil
        onEnd(nil)
    }
}

final class DemoScopeBackend: ScopeBackend {
    let source = DemoScopeSource()
    private let lock = NSLock()
    var name: String { "Demo oscilloscope (simulated signals)" }
    var serial: String { "DEMO" }
    var isDemo: Bool { true }

    func apply(ranges: [VoltRange], rate: RawRate, channels: Int, ac: [Bool]) throws {
        lock.lock(); defer { lock.unlock() }
        source.channels = channels
        source.rawRate = rate.rate
        source.gainIndex = ranges.map { $0.index } + [5, 5]
    }

    func setCalibrationFrequency(_ hz: Double) throws {
        lock.lock(); source.calibrationFrequency = hz; lock.unlock()
    }

    func startSampling() throws {}
    func stopSampling() throws {}

    func makeStream(transferSize: Int, handler: @escaping BulkStream.Handler,
                    onEnd: @escaping BulkStream.EndHandler) -> AcquisitionStream {
        lock.lock()
        let bps = source.rawRate * Double(source.channels)
        let ch = source.channels
        lock.unlock()
        return DemoStream(bytesPerSecond: bps, produce: { [weak self] bytes in
            guard let self else { return [] }
            self.lock.lock(); defer { self.lock.unlock() }
            return self.source.next(count: max(1, bytes / ch))
        }, handler: handler, onEnd: onEnd)
    }

    func readCalibration() -> ScopeCalibration? { ScopeCalibration() }
    func writeCalibration(_ cal: ScopeCalibration) throws {}
}

// MARK: - Logic analyser backends

protocol LogicBackend: AnyObject {
    var name: String { get }
    var isDemo: Bool { get }
    func start(sampleRate: Double, wide: Bool) throws
    func makeStream(transferSize: Int, handler: @escaping BulkStream.Handler,
                    onEnd: @escaping BulkStream.EndHandler) -> AcquisitionStream
}

final class HardwareLogicBackend: LogicBackend {
    let la: FX2LogicAnalyzer
    init(_ la: FX2LogicAnalyzer) { self.la = la }
    var name: String { "Hantek 6022BL logic analyser · fx2lafw \(la.version.major).\(la.version.minor)" }
    var isDemo: Bool { false }
    func start(sampleRate: Double, wide: Bool) throws { try la.start(sampleRate: sampleRate, wide: wide) }
    func makeStream(transferSize: Int, handler: @escaping BulkStream.Handler,
                    onEnd: @escaping BulkStream.EndHandler) -> AcquisitionStream {
        la.makeStream(transferSize: transferSize, handler: handler, onEnd: onEnd)
    }
}

final class DemoLogicBackend: LogicBackend {
    var name: String { "Demo logic analyser (simulated UART, I²C, SPI, PWM)" }
    var isDemo: Bool { true }
    private var rate: Double = 4e6
    private var wide = true
    private var pattern: [UInt16] = []
    private var pos = 0

    func start(sampleRate: Double, wide: Bool) throws {
        self.rate = sampleRate
        self.wide = wide
        pattern = DemoLogicSource.capture(sampleRate: sampleRate, count: max(50_000, min(Int(sampleRate * 0.1), 4_000_000)))
        pos = 0
    }

    func makeStream(transferSize: Int, handler: @escaping BulkStream.Handler,
                    onEnd: @escaping BulkStream.EndHandler) -> AcquisitionStream {
        let bps = rate * (wide ? 2 : 1)
        return DemoStream(bytesPerSecond: bps, produce: { [weak self] bytes in
            guard let self, !self.pattern.isEmpty else { return [] }
            var out: [UInt8] = []
            let n = self.wide ? bytes / 2 : bytes
            out.reserveCapacity(bytes)
            for _ in 0..<n {
                let v = self.pattern[self.pos]
                self.pos = (self.pos + 1) % self.pattern.count
                out.append(UInt8(v & 0xFF))
                if self.wide { out.append(UInt8(v >> 8)) }
            }
            return out
        }, handler: handler, onEnd: onEnd)
    }
}
