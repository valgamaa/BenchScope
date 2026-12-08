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
    @StateObject var textScale = TextScale.shared

    var body: some Scene {
        WindowGroup("BenchScope") {
            ContentView()
                .environmentObject(model)
                // Base size for ordinary control text (labels, pickers, toggles, buttons).
                .font(.ui(13))
                .controlSize(TextScale.regular)
                // Rebuild the whole tree, including Canvas drawing, when the text size changes.
                .id(textScale.value)
                .frame(minWidth: 1000, minHeight: 640)
        }
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Bigger Text") { textScale.bigger() }
                    .keyboardShortcut("+", modifiers: .command)
                    .disabled(!textScale.canGrow)
                Button("Smaller Text") { textScale.smaller() }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(!textScale.canShrink)
                Button("Default Text Size") { textScale.reset() }
                    .keyboardShortcut("0", modifiers: .command)
                Divider()
            }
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
