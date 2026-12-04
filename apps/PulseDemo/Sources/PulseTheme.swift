import SwiftUI
#if canImport(UIKit)
    import UIKit
#else
    import AppKit
#endif

enum PulseTheme {
    static let paper = adaptive(light: 0xF6F2EF, dark: 0x191717)
    static let surface = adaptive(light: 0xFFFCF8, dark: 0x252121)
    static let ink = adaptive(light: 0x191414, dark: 0xF6F2EF)
    static let muted = adaptive(light: 0x625B55, dark: 0xCABFB8)
    static let rule = adaptive(light: 0xD7CEC7, dark: 0x675B54)
    static let watch = Color(red: 38 / 255, green: 52 / 255, blue: 62 / 255)
    static let watchInk = Color(red: 249 / 255, green: 246 / 255, blue: 236 / 255)
    static let watchMuted = Color(red: 214 / 255, green: 217 / 255, blue: 212 / 255)
    static let ochre = Color(red: 216 / 255, green: 173 / 255, blue: 85 / 255)
    static let actionInk = adaptive(light: 0x191414, dark: 0x191414)
    static let danger = adaptive(light: 0x8B2F27, dark: 0xFF9B8D)

    static let pageTitle = Font.system(.largeTitle, design: .serif, weight: .medium)
    static let sectionTitle = Font.system(.title2, design: .serif, weight: .medium)

    /// A color with one value for light and one for dark appearance, on iOS and macOS.
    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        #if canImport(UIKit)
            Color(
                uiColor: UIColor { traits in
                    color(traits.userInterfaceStyle == .dark ? dark : light)
                })
        #else
            Color(
                nsColor: NSColor(name: nil) { look in
                    color(look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
                })
        #endif
    }

    #if canImport(UIKit)
        private static func color(_ hex: UInt32) -> UIColor {
            UIColor(
                red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    #else
        private static func color(_ hex: UInt32) -> NSColor {
            NSColor(
                srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    #endif

    /// The raised card on a grouped list.
    static var card: Color {
        #if canImport(UIKit)
            Color(uiColor: .secondarySystemGroupedBackground)
        #else
            Color(nsColor: .controlBackgroundColor)
        #endif
    }
}

/// iOS-only presentation settings that have no meaning on the Mac.
extension View {
    @ViewBuilder func inlineNavigationTitle() -> some View {
        #if os(iOS)
            navigationBarTitleDisplayMode(.inline)
        #else
            self
        #endif
    }

    @ViewBuilder func numberEntry(decimal: Bool = false) -> some View {
        #if os(iOS)
            keyboardType(decimal ? .decimalPad : .numberPad)
        #else
            self
        #endif
    }

    @ViewBuilder func noAutocapitalization() -> some View {
        #if os(iOS)
            textInputAutocapitalization(.never)
        #else
            self
        #endif
    }
}

/// One continuous stroke, with an open bowl. Coordinates also define the app icon.
struct PulseMark: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
        }
        var path = Path()
        path.move(to: p(0.27, 0.88))
        path.addLine(to: p(0.27, 0.15))
        path.addLine(to: p(0.52, 0.15))
        path.addCurve(to: p(0.79, 0.34), control1: p(0.70, 0.15), control2: p(0.79, 0.21))
        path.addCurve(to: p(0.52, 0.53), control1: p(0.79, 0.47), control2: p(0.67, 0.53))
        path.addLine(to: p(0.43, 0.53))
        return path
    }
}

struct PulseBrand: View {
    var body: some View {
        HStack(spacing: 7) {
            PulseMark()
                .stroke(
                    PulseTheme.ink,
                    style: StrokeStyle(lineWidth: 2.66, lineCap: .round, lineJoin: .round)
                )
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            Text("Pulse")
                .font(.system(.title2, design: .serif, weight: .semibold))
                .foregroundStyle(PulseTheme.ink)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pulse")
    }
}

struct PulseRule: View {
    var body: some View {
        Rectangle().fill(PulseTheme.rule).frame(height: 1).accessibilityHidden(true)
    }
}

struct PulsePrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(PulseTheme.actionInk)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(
                PulseTheme.ochre.opacity(configuration.isPressed ? 0.78 : 1),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .opacity(enabled ? 1 : 0.55)
    }
}

struct PulseSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(PulseTheme.ink)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(
                configuration.isPressed ? PulseTheme.rule.opacity(0.5) : PulseTheme.surface,
                in: RoundedRectangle(cornerRadius: 10)
            )
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(PulseTheme.rule, lineWidth: 1))
            .opacity(enabled ? 1 : 0.55)
    }
}

struct PulseWatchButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(PulseTheme.watchInk)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(
                configuration.isPressed ? PulseTheme.watchInk.opacity(0.12) : .clear,
                in: RoundedRectangle(cornerRadius: 10)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10).strokeBorder(PulseTheme.watchMuted, lineWidth: 1)
            )
    }
}

struct PulseBackButton: View {
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Back", systemImage: "chevron.left")
                .font(.body.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(PulseTheme.ink)
        .disabled(disabled)
        .accessibilityIdentifier("back")
    }
}
