import BenchCore
import Foundation

public enum KnownIDs {
    /// 6022BL with the H/P button in scope position, before firmware upload.
    public static let scopeBlank = (vid: UInt16(0x04B4), pid: UInt16(0x602A))
    /// 6022BL running the Ho-Ro DSO6022BL firmware.
    public static let scopeReady = (vid: UInt16(0x04B5), pid: UInt16(0x602A))
    /// 6022BE (same protocol; handled with the BL firmware is NOT safe, so only detected).
    public static let scope6022BEBlank = (vid: UInt16(0x04B4), pid: UInt16(0x6022))
    /// 6022BL in logic analyser position (Saleae Logic clone ID from its EEPROM).
    public static let logicBlank = (vid: UInt16(0x0925), pid: UInt16(0x3881))
    /// Running sigrok fx2lafw 16-channel firmware.
    public static let logicReady = (vid: UInt16(0x1D50), pid: UInt16(0x608D))
}

public enum FX2 {
    /// Loads firmware into FX2 RAM. The device disconnects and re-enumerates afterwards.
    public static func upload(_ h: USBDeviceHandle, segments: [FirmwareSegment]) throws {
        try h.controlOut(request: 0xA0, value: 0xE600, data: [0x01])  // hold 8051 in reset
        for seg in segments {
            var offset = 0
            while offset < seg.bytes.count {
                let n = min(4096, seg.bytes.count - offset)
                try h.controlOut(request: 0xA0, value: UInt16(seg.address + offset),
                                 data: Array(seg.bytes[offset..<(offset + n)]))
                offset += n
            }
        }
        // Release reset; the device usually drops off the bus straight away, so ignore errors.
        try? h.controlOut(request: 0xA0, value: 0xE600, data: [0x00])
    }

    public static var scopeFirmware: [FirmwareSegment] {
        (try? IntelHex.parse(EmbeddedFirmware.scope6022BLHex)) ?? []
    }

    public static var logicFirmware: [FirmwareSegment] {
        guard let data = Data(base64Encoded: EmbeddedFirmware.fx2lafw16chBase64) else { return [] }
        return [FirmwareSegment(address: 0, bytes: [UInt8](data))]
    }
}

/// Hantek 6022BL in oscilloscope mode, running the Ho-Ro firmware.
public final class Hantek6022Scope {
    public let usb: USBDeviceHandle
    public static let dataEndpoint: UInt8 = 0x86

    public init(usb: USBDeviceHandle) throws {
        self.usb = usb
        try usb.claim(interface: 0)
    }

    public var serial: String { usb.serial ?? "unknown" }
    /// Firmware version from bcdDevice, e.g. 0x0210.
    public var firmwareVersion: UInt16 { usb.bcdDevice }

    public func setGain(channel: Int, hwGain: UInt8) throws {
        try usb.controlOut(request: channel == 0 ? 0xE0 : 0xE1, data: [hwGain])
    }

    public func setSampleRate(id: UInt8) throws { try usb.controlOut(request: 0xE2, data: [id]) }
    public func setChannelCount(_ n: Int) throws { try usb.controlOut(request: 0xE4, data: [UInt8(n)]) }

    /// AC coupling needs the well-known AC/DC hardware modification; without it the command is harmless.
    public func setCoupling(ac: [Bool]) throws {
        var v: UInt8 = 0
        if !(ac.first ?? false) { v |= 0x01 }
        if !(ac.dropFirst().first ?? false) { v |= 0x10 }
        try usb.controlOut(request: 0xE5, data: [v])
    }

    public func setCalibrationFrequency(_ hz: Double) throws {
        guard let code = ScopeSpec.calibrationCode(frequency: hz) else { return }
        try usb.controlOut(request: 0xE6, data: [code])
    }

    public func startSampling() throws { try usb.controlOut(request: 0xE3, data: [0x01]) }
    public func stopSampling() throws { try usb.controlOut(request: 0xE3, data: [0x00]) }

    /// Reads factory/user calibration from EEPROM offset 8 (80 bytes).
    public func readCalibration() throws -> ScopeCalibration {
        let bytes = try usb.controlIn(request: 0xA2, value: 8, length: 80)
        return ScopeCalibration(eeprom: bytes)
    }

    /// Writes calibration to EEPROM offset 8. Never touches bytes 0...7 (USB IDs).
    public func writeCalibration(_ cal: ScopeCalibration) throws {
        let bytes = cal.eepromBytes()
        precondition(bytes.count == 80)
        try usb.controlOut(request: 0xA2, value: 8, data: bytes, timeout: 3000)
    }

    public func makeStream(transferSize: Int, transfers: Int = 16, handler: @escaping BulkStream.Handler,
                           onEnd: @escaping BulkStream.EndHandler) -> BulkStream {
        BulkStream(device: usb, endpoint: Self.dataEndpoint, transferSize: transferSize, transferCount: transfers,
                   timeout: 2000, handler: handler, onEnd: onEnd)
    }
}

/// Hantek 6022BL in logic analyser mode, running sigrok fx2lafw (16 channel build).
public final class FX2LogicAnalyzer {
    public let usb: USBDeviceHandle
    public static let dataEndpoint: UInt8 = 0x82
    public private(set) var version: (major: UInt8, minor: UInt8) = (0, 0)

    public init(usb: USBDeviceHandle) throws {
        self.usb = usb
        try usb.claim(interface: 0)
        let v = try usb.controlIn(request: 0xB0, length: 2)
        if v.count == 2 { version = (v[0], v[1]) }
    }

    public func start(sampleRate: Double, wide: Bool) throws {
        guard let cmd = LogicSpec.startCommand(sampleRate: sampleRate, wide: wide) else {
            throw USBError(-2, "unsupported sample rate \(sampleRate)")
        }
        try usb.controlOut(request: 0xB1, data: cmd)
    }

    public func makeStream(transferSize: Int, transfers: Int = 32, handler: @escaping BulkStream.Handler,
                           onEnd: @escaping BulkStream.EndHandler) -> BulkStream {
        BulkStream(device: usb, endpoint: Self.dataEndpoint, transferSize: transferSize, transferCount: transfers,
                   timeout: 1000, handler: handler, onEnd: onEnd)
    }
}

public enum ConnectedDevice {
    case scope(Hantek6022Scope)
    case logic(FX2LogicAnalyzer)
}

/// Watches the bus, uploads firmware when a blank 6022BL appears, and hands over ready devices.
public final class DeviceManager {
    public enum Event {
        case status(String)
        case connected(ConnectedDevice)
        case disconnected
        case error(String)
    }

    public let context: USBContext
    private let queue = DispatchQueue(label: "BenchScope.device-manager")
    private var timer: DispatchSourceTimer?
    private var current: USBDeviceID?
    private var lastUpload: [USBDeviceID: Date] = [:]
    private var failedOpen: [USBDeviceID: Int] = [:]
    public var onEvent: ((Event) -> Void)?

    public init() throws {
        context = try USBContext()
    }

    public func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(700))
        t.setEventHandler { [weak self] in self?.scan() }
        t.resume()
        timer = t
    }

    public func stop() {
        timer?.cancel()
        timer = nil
    }

    /// Call when the app releases the current device (e.g. after an error) so it can be re-opened.
    public func forget() {
        queue.async { self.current = nil }
    }

    private func emit(_ e: Event) {
        let cb = onEvent
        DispatchQueue.main.async { cb?(e) }
    }

    private func scan() {
        let devices = context.devices()
        if let cur = current {
            if !devices.contains(cur) {
                current = nil
                emit(.disconnected)
            }
            return
        }
        func match(_ d: USBDeviceID, _ id: (vid: UInt16, pid: UInt16)) -> Bool { d.vid == id.vid && d.pid == id.pid }

        if let d = devices.first(where: { match($0, KnownIDs.scopeReady) }) {
            open(d) { try .scope(Hantek6022Scope(usb: $0)) }
        } else if let d = devices.first(where: { match($0, KnownIDs.logicReady) }) {
            open(d) { try .logic(FX2LogicAnalyzer(usb: $0)) }
        } else if let d = devices.first(where: { match($0, KnownIDs.scopeBlank) }) {
            upload(d, firmware: FX2.scopeFirmware, what: "oscilloscope")
        } else if let d = devices.first(where: { match($0, KnownIDs.logicBlank) }) {
            upload(d, firmware: FX2.logicFirmware, what: "logic analyser")
        } else if devices.contains(where: { match($0, KnownIDs.scope6022BEBlank) }) {
            emit(.status("Found a 6022BE. This build only loads 6022BL firmware."))
        }
    }

    private func open(_ d: USBDeviceID, make: (USBDeviceHandle) throws -> ConnectedDevice) {
        do {
            let h = try context.open(d)
            let dev = try make(h)
            current = d
            failedOpen[d] = nil
            emit(.connected(dev))
        } catch {
            let n = (failedOpen[d] ?? 0) + 1
            failedOpen[d] = n
            // Freshly re-enumerated devices can refuse the first open; only report persistent failures.
            if n == 4 { emit(.error("Could not open the device: \(error)")) }
        }
    }

    private func upload(_ d: USBDeviceID, firmware: [FirmwareSegment], what: String) {
        if let t = lastUpload[d], Date().timeIntervalSince(t) < 6 { return }
        lastUpload[d] = Date()
        emit(.status("Loading \(what) firmware…"))
        do {
            let h = try context.open(d)
            try FX2.upload(h, segments: firmware)
        } catch {
            emit(.error("Firmware upload failed: \(error)"))
        }
    }
}
