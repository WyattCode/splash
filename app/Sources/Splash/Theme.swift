import SwiftUI

/// The window's surfaces, a step apart so that its three columns read apart: the sidebar the
/// deepest, the chat list between it and the content.
extension Color {
    static let sidebarSurface = surface(light: 0xEEF1F2, dark: 0x222729)
    static let listSurface = surface(light: 0xF7F8F9, dark: 0x1B1F21)
    static let contentSurface = surface(light: 0xFFFFFF, dark: 0x16191B)
    /// Words on the mark's color: white on its deep shade, deep green on its bright one.
    static let onSplash = surface(light: 0xFFFFFF, dark: 0x052A29)

    private static func surface(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

/// The app's type, two points over the system's sizes, so that the window reads at ease. The root
/// of a window or a panel sets `appBody`, for the text that names no size.
extension Font {
    @MainActor static var appTitle: Font { Font.system(size: zoomed(26), weight: .bold) }
    @MainActor static var appHeadline: Font { Font.system(size: zoomed(15), weight: .bold) }
    @MainActor static var appBody: Font { Font.system(size: zoomed(15)) }
    @MainActor static var appCallout: Font { Font.system(size: zoomed(14)) }
    @MainActor static var appSubheadline: Font { Font.system(size: zoomed(12.5)) }
    @MainActor static var appCaption: Font { Font.system(size: zoomed(12)) }
}

/// The one button a screen asks to be pressed, filled with the mark's color; gray while it can't
/// be. The system's prominent button writes in white on it, which the bright shade can't carry.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var size

    func makeBody(configuration: Configuration) -> some View {
        let large = size == .large || size == .extraLarge
        configuration.label
            .fontWeight(.semibold)
            .lineLimit(1)
            .foregroundStyle(isEnabled ? AnyShapeStyle(Color.onSplash) : AnyShapeStyle(.tertiary))
            .padding(.horizontal, large ? zoomed(26) : zoomed(16))
            .frame(height: large ? zoomed(44) : zoomed(34))
            .background(isEnabled ? AnyShapeStyle(Color.splash) : AnyShapeStyle(.quaternary), in: .rect(cornerRadius: large ? zoomed(12) : zoomed(10)))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(.rect)
    }
}

/// A screen's other buttons, as tall as its primary one, on a quiet fill.
struct SoftButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var size

    func makeBody(configuration: Configuration) -> some View {
        let large = size == .large || size == .extraLarge
        configuration.label
            .fontWeight(.semibold)
            .lineLimit(1)
            .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .padding(.horizontal, large ? zoomed(26) : zoomed(16))
            .frame(height: large ? zoomed(44) : zoomed(34))
            .background(.quaternary.opacity(configuration.isPressed ? 1 : 0.7), in: .rect(cornerRadius: large ? zoomed(12) : zoomed(10)))
            .contentShape(.rect)
    }
}

extension ButtonStyle where Self == SoftButtonStyle {
    static var soft: SoftButtonStyle { SoftButtonStyle() }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
}
