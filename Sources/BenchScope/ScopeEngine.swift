import BenchCore
import Foundation

/// Everything the acquisition thread needs, captured as a value from the UI settings.
struct ScopeEngineConfig: Equatable {
    var running = true
    var plan: AcquisitionPlan
    var enabled: [Bool]
    var ranges: [VoltRange]
    var ac: [Bool]
    var probe: [Double]
    var inverted: [Bool]
    var trigger: TriggerSettings
    var calibrationFrequency: Double
    var fftEnabled: Bool
    var fftSource: Int
    var fftWindow: WindowFunction

    /// Hardware-relevant part; a change here restarts the acquisition.
    var hardwareKey: String {
        "\(plan.rateID)/\(plan.channels)/\(ranges.map { $0.hwGain })/\(ac)"
    }
}

struct ScopeEngineOutput {
    var frame: ScopeFrame
    /// Longer record (whole block) for the FFT.
    var spectrum: Spectrum?
    var measurements: [WaveMeasurements?]
    var status: String
}

/// Runs the acquisition loop on its own thread.
final class ScopeEngine {
    private let backend: ScopeBackend
    private let lock = NSCondition()
    private var config: ScopeEngineConfig
    private var generation = 0
    private var exit = false
    private var thread: Thread?
    private var appliedHardwareKey = ""
    private var appliedCalFreq: Double = -1
    private var calibration: ScopeCalibration
    private var pendingJobs: [() -> Void] = []

    var onOutput: ((ScopeEngineOutput) -> Void)?
    var onStatus: ((String) -> Void)?
    var onStoppedBySingle: (() -> Void)?
    var onFatalError: ((String) -> Void)?

    init(backend: ScopeBackend, config: ScopeEngineConfig, calibration: ScopeCalibration) {
        self.backend = backend
        self.config = config
        self.calibration = calibration
    }

    func start() {
        let t = Thread { [weak self] in self?.loop() }
        t.name = "BenchScope.scope-engine"
        t.qualityOfService = .userInitiated
        thread = t
        t.start()
    }

    func shutdown() {
        lock.lock()
        exit = true
        generation += 1
        lock.broadcast()
        lock.unlock()
    }

    func update(_ c: ScopeEngineConfig) {
        lock.lock()
        if c != config {
            config = c
            generation += 1
            lock.broadcast()
        }
        lock.unlock()
    }

    func setCalibration(_ c: ScopeCalibration) {
        lock.lock()
        calibration = c
        generation += 1
        lock.unlock()
    }

    /// Runs a job on the engine thread between acquisitions.
    func enqueue(_ job: @escaping () -> Void) {
        lock.lock()
        pendingJobs.append(job)
        generation += 1
        lock.broadcast()
        lock.unlock()
    }

    private func snapshot() -> (ScopeEngineConfig, Int, ScopeCalibration, Bool, [() -> Void]) {
        lock.lock()
        defer { lock.unlock() }
        while !exit && !config.running && pendingJobs.isEmpty {
            lock.wait()
        }
        let jobs = pendingJobs
        pendingJobs.removeAll()
        return (config, generation, calibration, exit, jobs)
    }

    private func currentGeneration() -> Int {
        lock.lock(); defer { lock.unlock() }
        return generation
    }

    private func emit(_ o: ScopeEngineOutput) {
        let cb = onOutput
        DispatchQueue.main.async { cb?(o) }
    }

    private func status(_ s: String) {
        let cb = onStatus
        DispatchQueue.main.async { cb?(s) }
    }

    private func loop() {
        var consecutiveErrors = 0
        while true {
            let (cfg, gen, cal, shouldExit, jobs) = snapshot()
            if shouldExit { break }
            for j in jobs { j() }
            if !jobs.isEmpty { appliedHardwareKey = ""; continue }
            do {
                try applyHardware(cfg)
                if cfg.plan.roll {
                    try runRoll(cfg, cal: cal, generation: gen)
                } else {
                    try runBlock(cfg, cal: cal, generation: gen)
                }
                consecutiveErrors = 0
            } catch {
                consecutiveErrors += 1
                status("USB error: \(error)")
                appliedHardwareKey = ""
                if consecutiveErrors >= 5 {
                    let cb = onFatalError
                    DispatchQueue.main.async { cb?("\(error)") }
                    break
                }
                Thread.sleep(forTimeInterval: 0.3)
            }
        }
        try? backend.stopSampling()
    }

    private func applyHardware(_ cfg: ScopeEngineConfig) throws {
        if cfg.hardwareKey != appliedHardwareKey {
            let rate = ScopeSpec.rawRates.first { $0.id == cfg.plan.rateID }!
            try backend.apply(ranges: Array(cfg.ranges.prefix(cfg.plan.channels)), rate: rate,
                              channels: cfg.plan.channels, ac: cfg.ac)
            appliedHardwareKey = cfg.hardwareKey
        }
        if cfg.calibrationFrequency != appliedCalFreq {
            try backend.setCalibrationFrequency(cfg.calibrationFrequency)
            appliedCalFreq = cfg.calibrationFrequency
        }
    }

    private func scales(_ cfg: ScopeEngineConfig, cal: ScopeCalibration) -> [ScopeConverter.ChannelScale] {
        (0..<cfg.plan.channels).map { ch in
            let r = cfg.ranges[ch]
            let gain = cal.gain(channel: ch, gainIndex: r.index)
            let sign: Double = cfg.inverted[ch] ? -1 : 1
            return ScopeConverter.ChannelScale(
                offsetCounts: cal.offset(channel: ch, gainIndex: r.index, rawRate: cfg.plan.rawRate),
                voltsPerCount: sign * gain * cfg.probe[ch] / r.countsPerVolt)
        }
    }

    private func transferSize(_ plan: AcquisitionPlan) -> Int {
        let bps = plan.rawRate * Double(plan.channels)
        return min(256 * 1024, max(512, Int(bps / 100)))
    }

    /// Streams raw data until `want` effective samples per channel were collected (or generation changes).
    private func capture(_ cfg: ScopeEngineConfig, scales: [ScopeConverter.ChannelScale], want: Int,
                         generation gen: Int) throws -> (data: [[Float]], clipped: [Bool], aborted: Bool) {
        let conv = ScopeConverter(interleave: cfg.plan.channels, oversample: cfg.plan.oversample, scales: scales)
        var out = Array(repeating: [Float](), count: cfg.plan.channels)
        for i in out.indices { out[i].reserveCapacity(want + 1024) }
        let done = DispatchSemaphore(value: 0)
        var endError: Error?
        let stream = backend.makeStream(transferSize: transferSize(cfg.plan), handler: { [weak self] buf in
            conv.feed(buf, into: &out)
            guard let self else { return false }
            return out[0].count < want && self.currentGeneration() == gen
        }, onEnd: { e in
            endError = e
            done.signal()
        })
        try stream.start()
        do {
            try backend.startSampling()
        } catch {
            stream.stop()
            done.wait()
            throw error
        }
        let rawBytes = Double((want * cfg.plan.oversample + ScopeSpec.discardSamples) * cfg.plan.channels)
        let expected = rawBytes / (cfg.plan.rawRate * Double(cfg.plan.channels))
        if done.wait(timeout: .now() + expected + 3) == .timedOut {
            stream.stop()
            done.wait()
        }
        if let e = endError { throw e }
        let aborted = out[0].count < want
        return (out, conv.clipped, aborted)
    }

    private func expand(_ data: [[Float]], cfg: ScopeEngineConfig) -> [[Float]] {
        (0..<2).map { ch in ch < data.count && cfg.enabled[ch] ? data[ch] : [] }
    }

    private func analyse(_ frame: ScopeFrame, block: [[Float]], cfg: ScopeEngineConfig) -> ([WaveMeasurements?], Spectrum?) {
        let meas: [WaveMeasurements?] = frame.samples.map { s in
            guard !s.isEmpty else { return nil }
            return Measure.measure(Array(s.prefix(frame.screenSamples)), sampleRate: frame.effectiveRate)
        }
        var spectrum: Spectrum? = nil
        if cfg.fftEnabled, cfg.fftSource < block.count, !block[cfg.fftSource].isEmpty {
            spectrum = Spectrum.compute(block[cfg.fftSource], sampleRate: frame.effectiveRate, window: cfg.fftWindow)
        }
        return (meas, spectrum)
    }

    private func runBlock(_ cfg: ScopeEngineConfig, cal: ScopeCalibration, generation gen: Int) throws {
        let want = ScopeFramer.blockLength(plan: cfg.plan)
        let result = try capture(cfg, scales: scales(cfg, cal: cal), want: want, generation: gen)
        if result.aborted || currentGeneration() != gen { return }
        let data = expand(result.data, cfg: cfg)
        let clipped = (0..<2).map { $0 < result.clipped.count ? result.clipped[$0] : false }
        let (frame, triggered) = ScopeFramer.makeFrame(channelData: data, plan: cfg.plan, trigger: cfg.trigger, clipped: clipped)
        switch cfg.trigger.mode {
        case .auto:
            let (m, sp) = analyse(frame, block: data, cfg: cfg)
            emit(ScopeEngineOutput(frame: frame, spectrum: sp, measurements: m, status: triggered ? "Trig'd" : "Auto"))
        case .normal, .single:
            guard triggered else {
                status("Waiting for trigger")
                return
            }
            let (m, sp) = analyse(frame, block: data, cfg: cfg)
            emit(ScopeEngineOutput(frame: frame, spectrum: sp, measurements: m, status: cfg.trigger.mode == .single ? "Stopped" : "Trig'd"))
            if cfg.trigger.mode == .single {
                lock.lock()
                config.running = false
                generation += 1
                lock.unlock()
                let cb = onStoppedBySingle
                DispatchQueue.main.async { cb?() }
            }
        }
    }

    private func runRoll(_ cfg: ScopeEngineConfig, cal: ScopeCalibration, generation gen: Int) throws {
        let conv = ScopeConverter(interleave: cfg.plan.channels, oversample: cfg.plan.oversample, scales: scales(cfg, cal: cal))
        let bufLock = NSLock()
        var roll = RollBuffer(channels: cfg.plan.channels, capacity: cfg.plan.screenSamples)
        var tmp = Array(repeating: [Float](), count: cfg.plan.channels)
        let done = DispatchSemaphore(value: 0)
        var endError: Error?
        let stream = backend.makeStream(transferSize: transferSize(cfg.plan), handler: { [weak self] buf in
            bufLock.lock()
            conv.feed(buf, into: &tmp)
            roll.append(tmp)
            for i in tmp.indices { tmp[i].removeAll(keepingCapacity: true) }
            bufLock.unlock()
            guard let self else { return false }
            return self.currentGeneration() == gen
        }, onEnd: { e in
            endError = e
            done.signal()
        })
        try stream.start()
        try backend.startSampling()
        status("Roll")
        while currentGeneration() == gen {
            if done.wait(timeout: .now() + 0.04) == .success {
                if let e = endError { throw e }
                return
            }
            bufLock.lock()
            let snap = roll.snapshot()
            let clip = conv.clipped
            bufLock.unlock()
            let data = expand(snap, cfg: cfg)
            let frame = ScopeFrame(effectiveRate: cfg.plan.effectiveRate, samples: data, xShift: 0,
                                   screenSamples: cfg.plan.screenSamples, triggered: false,
                                   clipped: (0..<2).map { $0 < clip.count ? clip[$0] : false }, roll: true)
            let meas: [WaveMeasurements?] = data.map { $0.isEmpty ? nil : Measure.measure($0, sampleRate: cfg.plan.effectiveRate) }
            emit(ScopeEngineOutput(frame: frame, spectrum: nil, measurements: meas, status: "Roll"))
        }
        stream.stop()
        done.wait()
        if let e = endError { throw e }
    }

    // MARK: - Zero-offset calibration

    /// Measures the ADC zero level for every range with the inputs grounded.
    /// Must be called via `enqueue` so it runs on the engine thread.
    func measureZeroOffsets(base: ScopeCalibration, progress: @escaping (Double) -> Void) throws -> ScopeCalibration {
        var cal = base
        let steps = ScopeSpec.voltRanges.count
        let unity = [ScopeConverter.ChannelScale(offsetCounts: 0, voltsPerCount: 1),
                     ScopeConverter.ChannelScale(offsetCounts: 0, voltsPerCount: 1)]
        for (k, range) in ScopeSpec.voltRanges.enumerated() {
            // Low-speed table: 1 MS/s, both channels.
            let ls = ScopeSpec.rawRates.first { $0.rate == 1e6 }!
            var c = config
            c.plan = AcquisitionPlan(rawRate: ls.rate, rateID: ls.id, oversample: 1, screenSamples: 1000, roll: false, channels: 2)
            c.ranges = [range, range]
            try backend.apply(ranges: [range, range], rate: ls, channels: 2, ac: [false, false])
            Thread.sleep(forTimeInterval: 0.05)
            let r = try capture(c, scales: unity, want: 40_000, generation: currentGeneration())
            for ch in 0..<2 where !r.data[ch].isEmpty {
                let mean = r.data[ch].reduce(0.0) { $0 + Double($1) } / Double(r.data[ch].count)
                cal.offsets[0][range.index][ch] = mean
                cal.offsets[1][range.index][ch] = mean
            }
            // High-speed table: 30 MS/s, CH1 only (only mode that uses it).
            let hs = ScopeSpec.rawRates.first { $0.rate == 30e6 }!
            c.plan = AcquisitionPlan(rawRate: hs.rate, rateID: hs.id, oversample: 1, screenSamples: 1000, roll: false, channels: 1)
            try backend.apply(ranges: [range], rate: hs, channels: 1, ac: [false, false])
            Thread.sleep(forTimeInterval: 0.05)
            let h = try capture(c, scales: [unity[0]], want: 100_000, generation: currentGeneration())
            if !h.data[0].isEmpty {
                cal.offsets[1][range.index][0] = h.data[0].reduce(0.0) { $0 + Double($1) } / Double(h.data[0].count)
            }
            let p = Double(k + 1) / Double(steps)
            DispatchQueue.main.async { progress(p) }
        }
        appliedHardwareKey = ""
        return cal
    }
}
