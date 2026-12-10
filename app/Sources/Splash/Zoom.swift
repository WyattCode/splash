import SwiftUI

/// How large the app draws, of its size as designed: what View ▸ Zoom In and Zoom Out change and
/// Actual Size sets back. Every length the app gives of its own goes through `zoomed`, and the
/// Chat's page is zoomed as a browser's, so that all of it grows and shrinks by one ratio. What
/// the system draws, as the title bar and the toolbar's own buttons, stays its size.
@MainActor @Observable
final class Zoom {
    /// The sizes to pick from: at the least, the smallest text still reads; at the most, the
    /// window's least width, 1338 points, still fits a laptop's screen.
    static let steps: [Double] = [0.8, 0.9, 1, 1.1, 1.25]
    static let shared = Zoom()
    var factor: Double = 1
    /// How often a size was asked for, each of which shows the size (`ZoomBadge`).
    var asked = 0
}

/// `length`, in points at the app's size as designed, at the size picked, in half points. A view
/// that reads it is drawn again as the size changes.
@MainActor
func zoomed(_ length: CGFloat) -> CGFloat {
    (length * Zoom.shared.factor * 2).rounded() / 2
}

extension AppState {
    /// The size the app draws at, one of `Zoom.steps`, kept for the next launch.
    var zoom: Double {
        get { Zoom.shared.factor }
        set {
            Zoom.shared.factor = newValue
            defaults.set(newValue, forKey: Preference.zoom)
            transcript.page.zoom(to: newValue)
        }
    }

    /// The size a step larger, or smaller, than the one drawn; nil at the end.
    var largerZoom: Double? { Zoom.steps.first { $0 > zoom } }
    var smallerZoom: Double? { Zoom.steps.last { $0 < zoom } }

    /// Zoom In, Zoom Out and Actual Size: each shows the size, at the end it can't pass too.
    func zoomIn() { askZoom(largerZoom ?? zoom) }
    func zoomOut() { askZoom(smallerZoom ?? zoom) }
    func zoomToActualSize() { askZoom(1) }

    private func askZoom(_ factor: Double) {
        if factor != zoom { zoom = factor }
        Zoom.shared.asked += 1
    }
}

/// The size, as one is asked for: its percentage between the buttons that change it, over the
/// window's content at its trailing edge, and read out. It goes two seconds after the last, though
/// not from under the pointer or VoiceOver. Its own size stays, so that its buttons don't move from under the pointer either.
struct ZoomBadge: View {
    static let stays = Duration.seconds(2)

    @Environment(AppState.self) private var state
    @State private var shown = false
    @State private var hovering = false
    @AccessibilityFocusState private var read: Bool

    private struct Showing: Equatable {
        let asked: Int
        let held: Bool
    }

    var body: some View {
        ZStack {
            if shown { badge.transition(.opacity) }
        }
        .animation(Motion.quick, value: shown)
        .onChange(of: Zoom.shared.asked) { AccessibilityNotification.Announcement(percentage).post() }
        .task(id: Showing(asked: Zoom.shared.asked, held: hovering || read)) {
            // None was asked for yet as the window opens.
            guard Zoom.shared.asked > opened else { return }
            shown = true
            guard !hovering && !read else { return }
            try? await Task.sleep(for: Self.stays)
            if !Task.isCancelled { shown = false }
        }
    }

    /// How often a size had been asked for as the window opened.
    @State private var opened = Zoom.shared.asked

    private var percentage: String { state.zoom.formatted(.percent.precision(.fractionLength(0))) }

    private var badge: some View {
        HStack(spacing: 4) {
            step("Zoom Out", "minus", off: state.smallerZoom == nil) { state.zoomOut() }
            Text(percentage)
                .font(.system(size: 15, weight: .semibold))
                .monospacedDigit()
                .frame(width: 52)
            step("Zoom In", "plus", off: state.largerZoom == nil) { state.zoomIn() }
            Divider().frame(height: 18).padding(.horizontal, 4)
            Button("Actual Size") { state.zoomToActualSize() }
                .font(.system(size: 13))
                .buttonStyle(HoverStyle(padding: EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10),
                                        shape: AnyShape(.capsule)))
                .disabled(state.zoom == 1)
        }
        .padding(6)
        .background(.regularMaterial, in: .capsule)
        .overlay { Capsule().strokeBorder(.separator) }
        .shadow(color: .black.opacity(0.2), radius: 10, y: 3)
        .onHover { hovering = $0 }
        .onDisappear { hovering = false }
        .accessibilityElement(children: .contain)
        .accessibilityFocused($read)
    }

    private func step(_ title: LocalizedStringKey, _ symbol: String, off: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(.circle)
        }
        .buttonStyle(HoverStyle(padding: EdgeInsets(), shape: AnyShape(.circle)))
        .disabled(off)
        .accessibilityLabel(title)
        .help(title)
    }
}
