import AppKit
import BenchCore
import BenchUSB
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    enum Mode {
        case none
        case scope(ScopeController)
        case logic(LogicController)
    }

    @Published private(set) var mode: Mode = .none
    @Published private(set) var status = "Looking for a Hantek 6022BL…"
    @Published var alert: String?

    private var manager: DeviceManager?
    private var hardwareConnected = false

    init() {
        do {
            let m = try DeviceManager()
            m.onEvent = { [weak self] e in Task { @MainActor in self?.handle(e) } }
            m.start()
            manager = m
        } catch {
            status = "USB is unavailable: \(error)"
        }
    }

    var isDemo: Bool {
        switch mode {
        case .scope(let s): return s.backend.isDemo
        case .logic(let l): return l.backend.isDemo
        case .none: return false
        }
    }

    var title: String {
        switch mode {
        case .scope(let s): return s.backend.name
        case .logic(let l): return l.backend.name
        case .none: return "BenchScope"
        }
    }

    private func handle(_ e: DeviceManager.Event) {
        switch e {
        case .status(let s):
            if !hardwareConnected { status = s }
        case .error(let s):
            status = s
        case .connected(let dev):
            hardwareConnected = true
            tearDown()
            switch dev {
            case .scope(let scope):
                let c = ScopeController(backend: HardwareScopeBackend(scope))
                c.onFatalError = { [weak self] err in self?.deviceFailed(err) }
                mode = .scope(c)
            case .logic(let la):
                mode = .logic(LogicController(backend: HardwareLogicBackend(la)))
            }
            status = "Connected"
        case .disconnected:
            hardwareConnected = false
            if !isDemo {
                tearDown()
                mode = .none
            }
            status = "Device unplugged. Looking for a Hantek 6022BL…"
        }
    }

    private func deviceFailed(_ err: String) {
        tearDown()
        mode = .none
        hardwareConnected = false
        status = "Lost contact with the scope (\(err)). Unplug it and plug it back in."
        manager?.forget()
    }

    private func tearDown() {
        switch mode {
        case .scope(let s): s.shutdown()
        case .logic(let l): l.shutdown()
        case .none: break
        }
    }

    func startDemoScope() {
        tearDown()
        mode = .scope(ScopeController(backend: DemoScopeBackend()))
    }

    func startDemoLogic() {
        tearDown()
        mode = .logic(LogicController(backend: DemoLogicBackend()))
    }

    func closeDemo() {
        tearDown()
        mode = .none
    }

    // MARK: Saving files

    static func save(text: String, suggestedName: String, type: UTType) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            do { try text.write(to: url, atomically: true, encoding: .utf8) } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    static func save(image: NSImage, suggestedName: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [.png]
        if panel.runModal() == .OK, let url = panel.url,
           let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
    }

    static var timestamp: String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}
