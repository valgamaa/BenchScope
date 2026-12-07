import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched with `swift run` (no app bundle).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct BenchScopeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject var model = AppModel()

    var body: some Scene {
        WindowGroup("BenchScope") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1000, minHeight: 640)
        }
        .commands {
            CommandMenu("Device") {
                Button("Demo Oscilloscope") { model.startDemoScope() }
                    .keyboardShortcut("1", modifiers: [.command, .option])
                Button("Demo Logic Analyser") { model.startDemoLogic() }
                    .keyboardShortcut("2", modifiers: [.command, .option])
                Button("Close Demo") { model.closeDemo() }
                    .disabled(!model.isDemo)
            }
        }
    }
}
