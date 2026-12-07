import BenchCore
import SwiftUI

enum Palette {
    static let ch = [Color(red: 0.98, green: 0.80, blue: 0.20), Color(red: 0.25, green: 0.78, blue: 0.95)]
    static let math = Color(red: 0.90, green: 0.35, blue: 0.85)
    static let fft = Color(red: 0.40, green: 0.90, blue: 0.45)
    static let cursor = Color(red: 1.0, green: 0.55, blue: 0.25)
    static let screen = Color(red: 0.06, green: 0.07, blue: 0.08)
    static let grid = Color.white.opacity(0.12)
    static let gridStrong = Color.white.opacity(0.28)
    static let logic = Color(red: 0.35, green: 0.90, blue: 0.55)
    static let decoderColors: [DecodedItem.Kind: Color] = [
        .data: Color(red: 0.30, green: 0.55, blue: 0.95),
        .address: Color(red: 0.85, green: 0.55, blue: 0.20),
        .start: Color(red: 0.30, green: 0.80, blue: 0.40),
        .stop: Color(red: 0.90, green: 0.35, blue: 0.35),
        .ack: Color(red: 0.35, green: 0.70, blue: 0.45),
        .nack: Color(red: 0.90, green: 0.30, blue: 0.30),
        .error: Color(red: 0.95, green: 0.20, blue: 0.20),
        .info: Color.gray,
    ]
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            switch model.mode {
            case .none:
                WelcomeView()
            case .scope(let c):
                ScopeView(c: c).id(ObjectIdentifier(c))
            case .logic(let c):
                LogicView(c: c).id(ObjectIdentifier(c))
            }
        }
        .navigationTitle(model.title)
    }
}

struct WelcomeView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "waveform.path.ecg.rectangle")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(.secondary)
            Text("BenchScope").font(.largeTitle.weight(.semibold))
            Text(model.status)
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 8) {
                Label("Set the H/P button on the 6022BL before plugging it in.", systemImage: "1.circle")
                Label("H (pressed in) starts the 2-channel oscilloscope.", systemImage: "2.circle")
                Label("P (released) starts the 16-channel logic analyser.", systemImage: "3.circle")
                Label("Firmware is loaded automatically each time the device is plugged in.", systemImage: "4.circle")
                Label("To switch modes, unplug, change the button, and plug back in.", systemImage: "5.circle")
            }
            .font(.body)
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
            HStack(spacing: 14) {
                Button("Try the demo oscilloscope") { model.startDemoScope() }
                Button("Try the demo logic analyser") { model.startDemoLogic() }
            }
            .controlSize(.large)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A small titled section used in the sidebars.
struct SideSection<Content: View>: View {
    let title: String
    var color: Color? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let color { Circle().fill(color).frame(width: 8, height: 8) }
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .textCase(.uppercase)
            }
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.07)))
    }
}

/// Label + control on one row.
struct Row<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content
    var body: some View {
        HStack {
            Text(label).foregroundStyle(.secondary).frame(width: 78, alignment: .leading)
            content
        }
        .font(.system(size: 12))
    }
}
