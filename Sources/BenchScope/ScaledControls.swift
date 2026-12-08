import AppKit
import SwiftUI

// AppKit-backed SwiftUI pickers (segmented controls and pop-up buttons) ignore `.font`, so they
// stay small when the app text size is raised. These two stand-ins draw their text in SwiftUI.

/// Segmented control whose labels follow the app text size.
struct SegPicker<T: Hashable>: View {
    @Binding var selection: T
    let options: [(value: T, label: String)]
    @Environment(\.isEnabled) private var isEnabled

    init(selection: Binding<T>, _ options: [(T, String)]) {
        _selection = selection
        self.options = options.map { (value: $0.0, label: $0.1) }
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                let selected = options[i].value == selection
                Button { selection = options[i].value } label: {
                    Text(options[i].label)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, S(3))
                        .padding(.horizontal, S(4))
                        .background(
                            RoundedRectangle(cornerRadius: S(4))
                                .fill(selected ? Color(nsColor: .controlColor) : .clear)
                                .shadow(color: .black.opacity(selected ? 0.18 : 0), radius: 0.5, y: 0.5)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fontWeight(selected ? .medium : .regular)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: S(5) + 2).fill(Color.secondary.opacity(0.16)))
        .opacity(isEnabled ? 1 : 0.5)
    }
}

/// Native pop-up menu (so the list itself behaves normally) whose closed state shows the
/// selected value at the app text size.
struct MenuPicker<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let label: (T) -> String
    /// Shorter text for the closed control, when the menu entries are long.
    let display: (T) -> String
    @Environment(\.isEnabled) private var isEnabled

    init(selection: Binding<T>, options: [T], display: ((T) -> String)? = nil, label: @escaping (T) -> String) {
        _selection = selection
        self.options = options
        self.label = label
        self.display = display ?? label
    }

    var body: some View {
        HStack(spacing: S(4)) {
            Text(display(selection)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down").font(.ui(8, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, S(6))
        .padding(.vertical, S(2))
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: S(5))
                .fill(Color(nsColor: .controlColor))
                .shadow(color: .black.opacity(0.2), radius: 0.5, y: 0.5)
        )
        .overlay(RoundedRectangle(cornerRadius: S(5)).stroke(Color.secondary.opacity(0.3), lineWidth: 0.5))
        .opacity(isEnabled ? 1 : 0.5)
        .allowsHitTesting(false)
        // The real pop-up sits underneath, nearly transparent, and takes the clicks.
        .background(
            Picker("", selection: $selection) {
                ForEach(options, id: \.self) { Text(label($0)).tag($0) }
            }
            .labelsHidden()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(0.02)
        )
    }
}

/// Pull-down menu button whose title follows the app text size (the native menu sits underneath).
struct ScaledMenu<Content: View>: View {
    let title: String
    var systemImage: String? = nil
    @ViewBuilder var content: Content
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: S(4)) {
            if let systemImage { Image(systemName: systemImage) }
            Text(title).lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.down").font(.ui(8, weight: .semibold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, S(6))
        .padding(.vertical, S(2))
        .background(
            RoundedRectangle(cornerRadius: S(5))
                .fill(Color(nsColor: .controlColor))
                .shadow(color: .black.opacity(0.2), radius: 0.5, y: 0.5)
        )
        .overlay(RoundedRectangle(cornerRadius: S(5)).stroke(Color.secondary.opacity(0.3), lineWidth: 0.5))
        .opacity(isEnabled ? 1 : 0.5)
        .allowsHitTesting(false)
        .background(
            Menu { content } label: { Text(title) }
                .menuIndicator(.hidden)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(0.02)
        )
        .fixedSize()
    }
}
