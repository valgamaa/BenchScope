import XCTest
@testable import BenchCore

final class BenchCoreTests: XCTestCase {
    func testIntelHexMergesRecords() throws {
        let hex = ":0400000001020304F2\n:020004000506EF\n:00000001FF\n"
        let segs = try IntelHex.parse(hex)
        XCTAssertEqual(segs, [FirmwareSegment(address: 0, bytes: [1, 2, 3, 4, 5, 6])])
    }

    func testIntelHexChecksum() {
        XCTAssertThrowsError(try IntelHex.parse(":0400000001020304F3\n"))
    }

    func testPlans() {
        let fast = ScopeSpec.plan(timebase: 1e-6, channels: 2)
        XCTAssertEqual(fast.rawRate, 15e6)
        XCTAssertEqual(fast.oversample, 1)
        let mid = ScopeSpec.plan(timebase: 1e-3, channels: 2)
        XCTAssertLessThanOrEqual(mid.rawRate, 10e6)
        XCTAssertGreaterThanOrEqual(mid.screenSamples, 5_000)
        let slow = ScopeSpec.plan(timebase: 1, channels: 2)
        XCTAssertTrue(slow.roll)
        XCTAssertLessThanOrEqual(slow.oversample, ScopeSpec.maxOversample)
        for tb in ScopeSpec.timebases {
            let p = ScopeSpec.plan(timebase: tb, channels: 1)
            XCTAssertGreaterThan(p.screenSamples, 1, "timebase \(tb)")
        }
    }

    func testCalibrationCodes() {
        XCTAssertEqual(ScopeSpec.calibrationCode(frequency: 1000), 1)
        XCTAssertEqual(ScopeSpec.calibrationCode(frequency: 32), 103)
        XCTAssertEqual(ScopeSpec.calibrationCode(frequency: 50), 105)
        XCTAssertEqual(ScopeSpec.calibrationCode(frequency: 1600), 216)
        for f in ScopeSpec.calibrationFrequencies { XCTAssertNotNil(ScopeSpec.calibrationCode(frequency: f), "\(f)") }
    }

    func testCalibrationRoundTrip() {
        var cal = ScopeCalibration()
        cal.offsets[0][3][1] = 130.4
        cal.gains[2][0] = 1.02
        let back = ScopeCalibration(eeprom: cal.eepromBytes())
        XCTAssertEqual(back.offsets[0][3][1], 130.4, accuracy: 0.005)
        XCTAssertEqual(back.gains[2][0], 1.02, accuracy: 0.002)
        XCTAssertEqual(back.offsets[1][0][0], 128, accuracy: 0.005)
    }

    func testConverterOversampling() {
        let conv = ScopeConverter(interleave: 2, oversample: 2,
                                  scales: [.init(offsetCounts: 128, voltsPerCount: 0.1), .init(offsetCounts: 128, voltsPerCount: 1)],
                                  discardSamples: 0)
        var out: [[Float]] = [[], []]
        conv.feed([138, 129, 140], into: &out)
        conv.feed([131, 0, 0], into: &out)
        XCTAssertEqual(out[0], [1.1])
        XCTAssertEqual(out[1], [2])
        XCTAssertTrue(conv.clipped[0])
    }

    func sine(_ n: Int, rate: Double, f: Double, amp: Double = 1, offset: Double = 0) -> [Float] {
        (0..<n).map { Float(offset + amp * sin(2 * .pi * f * Double($0) / rate)) }
    }

    func testTriggerFindsRisingEdge() {
        let s = sine(1000, rate: 1000, f: 10)
        let t = Trigger.find(s, level: 0.5, hysteresis: 0.05, slope: .rising, range: 1..<1000)
        XCTAssertNotNil(t)
        // asin(0.5)/(2π·10) s = 8.33 ms = 8.33 samples
        XCTAssertEqual(t!, 8.33, accuracy: 0.05)
        let f = Trigger.find(s, level: 0.5, hysteresis: 0.05, slope: .falling, range: 1..<1000)
        XCTAssertEqual(f!, 41.67, accuracy: 0.05)
    }

    func testMeasurementsSine() {
        let s = sine(100_000, rate: 1e6, f: 1000, amp: 2, offset: 0.5)
        let m = Measure.measure(s, sampleRate: 1e6)
        XCTAssertEqual(m.frequency!, 1000, accuracy: 0.5)
        XCTAssertEqual(m.peakToPeak, 4, accuracy: 0.01)
        XCTAssertEqual(m.mean, 0.5, accuracy: 0.01)
        XCTAssertEqual(m.acRMS, 2 / 2.0.squareRoot(), accuracy: 0.01)
        XCTAssertEqual(m.dutyCycle!, 0.5, accuracy: 0.01)
    }

    func testMeasurementsSquare() {
        let s: [Float] = (0..<10_000).map { ($0 % 100) < 25 ? 3.3 : 0 }
        let m = Measure.measure(s, sampleRate: 1e5)
        XCTAssertEqual(m.frequency!, 1000, accuracy: 1)
        XCTAssertEqual(m.dutyCycle!, 0.25, accuracy: 0.01)
        XCTAssertEqual(m.top, 3.3, accuracy: 0.05)
        XCTAssertEqual(m.base, 0, accuracy: 0.05)
    }

    func testSpectrumPeak() {
        let s = sine(8192, rate: 100e3, f: 5000, amp: 1)
        let sp = Spectrum.compute(s, sampleRate: 100e3, window: .flatTop)!
        let p = sp.peaks(count: 1).first!
        XCTAssertEqual(p.frequency, 5000, accuracy: 20)
        XCTAssertEqual(p.magnitude, 1 / 2.0.squareRoot(), accuracy: 0.01)
    }

    func testLogicTriggerAndPretrigger() {
        var trig = LogicTrigger()
        trig.conditions[3] = .rising
        let acq = LogicAcquirer(wide: true, totalSamples: 100, preTriggerFraction: 0.2, trigger: trig)
        var data: [UInt16] = Array(repeating: 0, count: 500)
        for i in 300..<500 { data[i] = 0x8 }
        XCTAssertTrue(acq.append(data))
        let cap = acq.capture(sampleRate: 1e6, channelCount: 16)
        XCTAssertEqual(cap.count, 100)
        XCTAssertEqual(cap.triggerIndex, 20)
        XCTAssertEqual(cap.samples[19], 0)
        XCTAssertEqual(cap.samples[20], 0x8)
    }

    func testWideByteFeedAcrossChunks() {
        let acq = LogicAcquirer(wide: true, totalSamples: 3, preTriggerFraction: 0, trigger: nil)
        [UInt8]([0x01, 0x02, 0x03]).withUnsafeBytes { _ = acq.feed($0) }
        [UInt8]([0x04, 0x05, 0x06]).withUnsafeBytes { _ = acq.feed($0) }
        let cap = acq.capture(sampleRate: 1, channelCount: 16)
        XCTAssertEqual(cap.samples, [0x0201, 0x0403, 0x0605])
    }

    func testStartCommand() {
        XCTAssertEqual(LogicSpec.startCommand(sampleRate: 24e6, wide: false), [0x40, 0, 1])
        XCTAssertEqual(LogicSpec.startCommand(sampleRate: 12e6, wide: true), [0x60, 0, 3])
        XCTAssertEqual(LogicSpec.startCommand(sampleRate: 20e3, wide: false), [0x00, 0x05, 0xDB])
        for r in LogicSpec.sampleRates { XCTAssertNotNil(LogicSpec.startCommand(sampleRate: r, wide: true), "\(r)") }
    }

    func testDemoDecoders() {
        let rate = 4e6
        let cap = LogicCapture(sampleRate: rate, channelCount: 16, samples: DemoLogicSource.capture(sampleRate: rate))
        var u = UARTConfig()
        u.channel = 0
        XCTAssertEqual(UARTDecoder.guessBaud(cap, channel: 0), 115_200)
        let text = String(decoding: UARTDecoder.decode(cap, u).compactMap { $0.value.map(UInt8.init) }, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("Hello from BenchScope!"), text)

        let i2c = I2CDecoder.decode(cap, I2CConfig())
        let addr = i2c.filter { $0.kind == .address }
        XCTAssertEqual(addr.map { $0.value }, [0x3C, 0x3C])
        XCTAssertEqual(i2c.filter { $0.kind == .data }.map { $0.value }, [0x00, 0xAF, 0x42])
        XCTAssertEqual(i2c.filter { $0.kind == .nack }.count, 1)
        XCTAssertEqual(i2c.filter { $0.kind == .stop }.count, 2)

        let spi = SPIDecoder.decode(cap, SPIConfig())
        XCTAssertEqual(spi.filter { $0.row == 0 }.map { $0.value }, [0x9F, 0, 0, 0])
        XCTAssertEqual(spi.filter { $0.row == 1 }.map { $0.value }, [0xFF, 0xEF, 0x40, 0x18])
        let pwm = cap.edgeStats(7, in: 0..<cap.count)
        XCTAssertEqual(pwm.frequency!, 1000, accuracy: 1)
        XCTAssertEqual(pwm.duty!, 0.3, accuracy: 0.01)
    }

    func testVCD() {
        let cap = LogicCapture(sampleRate: 1e6, channelCount: 2, samples: [0, 1, 3, 2])
        let v = Export.vcd(cap, channelNames: ["A", "B"])
        XCTAssertTrue(v.contains("$var wire 1 ! A $end"))
        XCTAssertTrue(v.contains("#1000000\n1!"))
        XCTAssertTrue(v.contains("#3000000\n0!"))
    }

    func testDemoScopePipeline() {
        let src = DemoScopeSource()
        src.rawRate = 1e6
        let plan = ScopeSpec.plan(timebase: 200e-6, channels: 2)
        src.rawRate = plan.rawRate
        let scales = (0..<2).map { _ in ScopeConverter.ChannelScale(offsetCounts: 128, voltsPerCount: 1 / 24.75) }
        let conv = ScopeConverter(interleave: 2, oversample: plan.oversample, scales: scales)
        var out: [[Float]] = [[], []]
        let need = ScopeFramer.blockLength(plan: plan)
        while out[0].count < need { conv.feed(src.next(count: 4096), into: &out) }
        var trig = TriggerSettings()
        trig.level = 0.2
        let (frame, triggered) = ScopeFramer.makeFrame(channelData: out, plan: plan, trigger: trig, clipped: conv.clipped)
        XCTAssertTrue(triggered)
        XCTAssertGreaterThanOrEqual(frame.samples[0].count, plan.screenSamples)
        let m = Measure.measure(Array(frame.samples[0].prefix(plan.screenSamples)), sampleRate: plan.effectiveRate)
        XCTAssertEqual(m.frequency!, 1234, accuracy: 10)
    }
}
