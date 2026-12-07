import CLibUSB
import Foundation

public struct USBError: Error, CustomStringConvertible {
    public let code: Int32
    public let context: String
    public init(_ code: Int32, _ context: String) {
        self.code = code
        self.context = context
    }
    public var description: String {
        let name = libusb_error_name(code).map { String(cString: $0) } ?? "\(code)"
        return "\(context): \(name)"
    }
    public var isNoDevice: Bool { code == Int32(LIBUSB_ERROR_NO_DEVICE.rawValue) }
}

/// Identifies a device on the bus.
public struct USBDeviceID: Hashable, CustomStringConvertible {
    public let vid: UInt16
    public let pid: UInt16
    public let bus: UInt8
    public let address: UInt8
    public var description: String { String(format: "%04x:%04x @ %d.%d", vid, pid, bus, address) }
}

/// Owns the libusb context and a background thread that services asynchronous transfers.
public final class USBContext {
    public let ctx: OpaquePointer
    private var eventThread: Thread?
    private let running = ManagedAtomicFlag(true)

    public init() throws {
        var c: OpaquePointer? = nil
        let r = libusb_init(&c)
        guard r == 0, let c else { throw USBError(r, "libusb_init") }
        ctx = c
        let flag = running
        let context = c
        let t = Thread {
            var tv = timeval(tv_sec: 0, tv_usec: 100_000)
            while flag.value {
                libusb_handle_events_timeout_completed(context, &tv, nil)
            }
        }
        t.name = "libusb-events"
        t.qualityOfService = .userInteractive
        t.start()
        eventThread = t
    }

    deinit {
        running.value = false
        // The event thread wakes up within 100 ms; give it a moment before tearing down.
        Thread.sleep(forTimeInterval: 0.15)
        libusb_exit(ctx)
    }

    /// Lists attached devices.
    public func devices() -> [USBDeviceID] {
        var list: UnsafeMutablePointer<OpaquePointer?>? = nil
        let n = libusb_get_device_list(ctx, &list)
        guard n >= 0, let list else { return [] }
        defer { libusb_free_device_list(list, 1) }
        var out: [USBDeviceID] = []
        for i in 0..<Int(n) {
            guard let dev = list[i] else { continue }
            var desc = libusb_device_descriptor()
            guard libusb_get_device_descriptor(dev, &desc) == 0 else { continue }
            out.append(USBDeviceID(vid: desc.idVendor, pid: desc.idProduct,
                                   bus: libusb_get_bus_number(dev), address: libusb_get_device_address(dev)))
        }
        return out
    }

    /// Opens the device with the given identity.
    public func open(_ id: USBDeviceID) throws -> USBDeviceHandle {
        var list: UnsafeMutablePointer<OpaquePointer?>? = nil
        let n = libusb_get_device_list(ctx, &list)
        guard n >= 0, let list else { throw USBError(Int32(n), "libusb_get_device_list") }
        defer { libusb_free_device_list(list, 1) }
        for i in 0..<Int(n) {
            guard let dev = list[i] else { continue }
            var desc = libusb_device_descriptor()
            guard libusb_get_device_descriptor(dev, &desc) == 0 else { continue }
            guard desc.idVendor == id.vid, desc.idProduct == id.pid,
                  libusb_get_bus_number(dev) == id.bus, libusb_get_device_address(dev) == id.address else { continue }
            var h: OpaquePointer? = nil
            let r = libusb_open(dev, &h)
            guard r == 0, let h else { throw USBError(r, "libusb_open \(id)") }
            var serial: String? = nil
            if desc.iSerialNumber != 0 {
                var buf = [UInt8](repeating: 0, count: 128)
                let len = libusb_get_string_descriptor_ascii(h, desc.iSerialNumber, &buf, Int32(buf.count))
                if len > 0 { serial = String(decoding: buf[0..<Int(len)], as: UTF8.self) }
            }
            return USBDeviceHandle(context: self, handle: h, id: id, bcdDevice: desc.bcdDevice, serial: serial)
        }
        throw USBError(Int32(LIBUSB_ERROR_NOT_FOUND.rawValue), "open \(id)")
    }
}

/// Minimal thread-safe boolean.
final class ManagedAtomicFlag {
    private let lock = NSLock()
    private var v: Bool
    init(_ v: Bool) { self.v = v }
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}

public final class USBDeviceHandle {
    public let context: USBContext
    public let handle: OpaquePointer
    public let id: USBDeviceID
    public let bcdDevice: UInt16
    public let serial: String?
    private var claimed: [Int32] = []

    init(context: USBContext, handle: OpaquePointer, id: USBDeviceID, bcdDevice: UInt16, serial: String?) {
        self.context = context
        self.handle = handle
        self.id = id
        self.bcdDevice = bcdDevice
        self.serial = serial
    }

    deinit {
        for i in claimed { libusb_release_interface(handle, i) }
        libusb_close(handle)
    }

    public func claim(interface: Int32 = 0) throws {
        var cfg: Int32 = 0
        if libusb_get_configuration(handle, &cfg) == 0 && cfg != 1 {
            _ = libusb_set_configuration(handle, 1)
        }
        let r = libusb_claim_interface(handle, interface)
        guard r == 0 else { throw USBError(r, "claim interface \(interface)") }
        claimed.append(interface)
    }

    /// Vendor OUT control transfer (bmRequestType 0x40).
    public func controlOut(request: UInt8, value: UInt16 = 0, index: UInt16 = 0, data: [UInt8] = [],
                           timeout: UInt32 = 1000) throws {
        var d = data
        let r = d.withUnsafeMutableBufferPointer { buf -> Int32 in
            libusb_control_transfer(handle, 0x40, request, value, index, buf.baseAddress, UInt16(buf.count), timeout)
        }
        guard r >= 0 else { throw USBError(r, String(format: "control out 0x%02x", request)) }
    }

    /// Vendor IN control transfer (bmRequestType 0xC0).
    public func controlIn(request: UInt8, value: UInt16 = 0, index: UInt16 = 0, length: Int,
                          timeout: UInt32 = 1000) throws -> [UInt8] {
        var d = [UInt8](repeating: 0, count: length)
        let r = d.withUnsafeMutableBufferPointer { buf -> Int32 in
            libusb_control_transfer(handle, 0xC0, request, value, index, buf.baseAddress, UInt16(buf.count), timeout)
        }
        guard r >= 0 else { throw USBError(r, String(format: "control in 0x%02x", request)) }
        return Array(d[0..<Int(r)])
    }

    public func clearHalt(endpoint: UInt8) {
        _ = libusb_clear_halt(handle, endpoint)
    }
}

// MARK: - Asynchronous bulk streaming

private func bulkStreamCallback(_ t: UnsafeMutablePointer<libusb_transfer>?) {
    guard let t, let ud = t.pointee.user_data else { return }
    let stream = Unmanaged<BulkStream>.fromOpaque(ud).takeUnretainedValue()
    stream.completed(t)
}

/// Keeps several bulk IN transfers queued so the FX2 FIFO never overflows.
/// The handler runs on the libusb event thread; return false from it to stop the stream.
public final class BulkStream {
    public typealias Handler = (UnsafeRawBufferPointer) -> Bool
    public typealias EndHandler = (Error?) -> Void

    private let device: USBDeviceHandle
    private let endpoint: UInt8
    private let transferSize: Int
    private let transferCount: Int
    private let timeout: UInt32
    private let handler: Handler
    private let onEnd: EndHandler
    private var transfers: [UnsafeMutablePointer<libusb_transfer>] = []
    private var buffers: [UnsafeMutablePointer<UInt8>] = []
    private let lock = NSLock()
    private var active = 0
    private var stopping = false
    private var error: Error?
    private var selfRef: Unmanaged<BulkStream>?

    public init(device: USBDeviceHandle, endpoint: UInt8, transferSize: Int, transferCount: Int = 16,
                timeout: UInt32 = 1000, handler: @escaping Handler, onEnd: @escaping EndHandler) {
        self.device = device
        self.endpoint = endpoint
        // Bulk transfers must be a multiple of the 512-byte packet size.
        self.transferSize = max(512, (transferSize + 511) / 512 * 512)
        self.transferCount = max(2, transferCount)
        self.timeout = timeout
        self.handler = handler
        self.onEnd = onEnd
    }

    public func start() throws {
        selfRef = Unmanaged.passRetained(self)
        let ud = UnsafeMutableRawPointer(selfRef!.toOpaque())
        lock.lock()
        defer { lock.unlock() }
        for _ in 0..<transferCount {
            guard let t = libusb_alloc_transfer(0) else { continue }
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: transferSize)
            t.pointee.dev_handle = device.handle
            t.pointee.endpoint = endpoint
            t.pointee.type = UInt8(LIBUSB_TRANSFER_TYPE_BULK.rawValue)
            t.pointee.timeout = timeout
            t.pointee.buffer = buf
            t.pointee.length = Int32(transferSize)
            t.pointee.num_iso_packets = 0
            t.pointee.callback = bulkStreamCallback
            t.pointee.user_data = ud
            transfers.append(t)
            buffers.append(buf)
        }
        for t in transfers {
            let r = libusb_submit_transfer(t)
            if r != 0 {
                error = USBError(r, "submit bulk transfer")
                stopping = true
                break
            }
            active += 1
        }
        if active == 0 {
            let e = error
            cleanup()
            selfRef?.release()
            selfRef = nil
            throw e ?? USBError(Int32(LIBUSB_ERROR_OTHER.rawValue), "no transfers submitted")
        }
        if stopping { cancelAll() }
    }

    /// Requests the stream to stop. `onEnd` is called once all transfers have finished.
    public func stop() {
        lock.lock()
        if !stopping {
            stopping = true
            cancelAll()
        }
        lock.unlock()
    }

    private func cancelAll() {
        for t in transfers { libusb_cancel_transfer(t) }
    }

    fileprivate func completed(_ t: UnsafeMutablePointer<libusb_transfer>) {
        lock.lock()
        let status = t.pointee.status
        let actual = Int(t.pointee.actual_length)
        let isStopping = stopping
        lock.unlock()

        if status == LIBUSB_TRANSFER_COMPLETED || status == LIBUSB_TRANSFER_TIMED_OUT {
            if actual > 0 && !isStopping {
                let keepGoing = handler(UnsafeRawBufferPointer(start: t.pointee.buffer, count: actual))
                if !keepGoing { stop() }
            }
        } else if status != LIBUSB_TRANSFER_CANCELLED {
            lock.lock()
            if error == nil {
                let code: Int32 = status == LIBUSB_TRANSFER_NO_DEVICE ? Int32(LIBUSB_ERROR_NO_DEVICE.rawValue)
                    : Int32(LIBUSB_ERROR_IO.rawValue)
                error = USBError(code, "bulk transfer status \(status.rawValue)")
            }
            lock.unlock()
            stop()
        }

        lock.lock()
        if !stopping {
            let r = libusb_submit_transfer(t)
            if r == 0 { lock.unlock(); return }
            if error == nil { error = USBError(r, "resubmit bulk transfer") }
            stopping = true
            cancelAll()
        }
        active -= 1
        let finished = active == 0
        lock.unlock()
        if finished {
            let e = error
            cleanup()
            onEnd(e)
            selfRef?.release()
            selfRef = nil
        }
    }

    private func cleanup() {
        for t in transfers { libusb_free_transfer(t) }
        for b in buffers { b.deallocate() }
        transfers.removeAll()
        buffers.removeAll()
    }
}
