import SwiftUI

/// App-wide text size. Every font and every text-dependent dimension in the app goes through
/// `Font.ui(...)` / `S(...)`, which multiply by `TextScale.current`. The root view applies
/// `.id(scale)` so the whole tree (including Canvas drawing) is rebuilt when it changes.
final class TextScale: ObservableObject {
    static let shared = TextScale()
    static let range: ClosedRange<Double> = 0.8...2.5
    static let defaultValue = 1.5
    private static let key = "textScale"
    private static let step = 0.1

    /// Read while building views and drawing canvases (always on the main thread).
    nonisolated(unsafe) private(set) static var current: CGFloat = CGFloat(defaultValue)

    @Published var value: Double {
        didSet {
            Self.current = CGFloat(value)
            UserDefaults.standard.set(value, forKey: Self.key)
        }
    }

    private init() {
        let stored = UserDefaults.standard.object(forKey: Self.key) as? Double ?? Self.defaultValue
        let v = min(max(stored, Self.range.lowerBound), Self.range.upperBound)
        value = v
        Self.current = CGFloat(v)
    }

    var canGrow: Bool { value < Self.range.upperBound - 0.001 }
    var canShrink: Bool { value > Self.range.lowerBound + 0.001 }

    func bigger() { set(value + Self.step) }
    func smaller() { set(value - Self.step) }
    func reset() { set(Self.defaultValue) }

    private func set(_ v: Double) {
        value = min(max((v * 10).rounded() / 10, Self.range.lowerBound), Self.range.upperBound)
    }

    /// Control size to use where the design asks for a small control: small controls are
    /// bumped up a size once text is noticeably enlarged.
    static var small: ControlSize { current >= 1.3 ? .regular : .small }
    static var mini: ControlSize { current >= 1.3 ? .small : .mini }
    /// Control size for ordinary controls.
    static var regular: ControlSize { current >= 1.3 ? .large : .regular }
}

/// Scales a text-dependent length (label widths, gutters, row heights) by the text size.
func S(_ x: CGFloat) -> CGFloat { (x * TextScale.current).rounded() }

extension Font {
    /// System font whose point size follows the app text size.
    static func ui(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size * TextScale.current, weight: weight, design: design)
    }
}
