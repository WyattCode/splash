import SwiftUI

/// The main window: the sidebar, and beside it the Chat or the Server, as the sidebar picks; it
/// opens on the Server, as the app starts models.
struct MainView: View {
    @Environment(AppState.self) private var state
    /// The room on the window's screen; nil while it is on none.
    @State private var screen: CGSize?

    var body: some View {
        // The window takes its least size from the frame alone, without laying the screens out.
        Offered {
            WithDrawer {
                content.animation(Motion.settle, value: state.server.stage)
                if state.available { StorageNotice() }
            }
        }
            .overlay(alignment: .topTrailing) { ZoomBadge().padding(12) }
            .frame(minWidth: leastWindowSize(on: screen).width, minHeight: leastWindowSize(on: screen).height)
            .background { MainWindow { screen = $0 } }
            .font(.appBody)
            // ⌘= zooms in as ⌘+ does, without Shift, as in a browser; the menu shows ⌘+ alone.
            .background {
                Button("Zoom In") { state.zoomIn() }
                    .keyboardShortcut("=")
                    .disabled(!state.available)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            .navigationTitle("Splash")
            .toolbar(removing: .title)
            .containerBackground(Color.contentSurface, for: .window)
            // The window would draw a band over the sidebar too once a transcript scrolls under the toolbar.
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .toolbar {
                if state.available {
                    ToolbarItem(placement: .navigation) { SidebarButton() }
                        .sharedBackgroundVisibility(.hidden)
                }
                // At the toolbar's end, clear of the sidebar: the terminal's button, then, while the
                // sidebar is hidden, the Server's, which the sidebar holds otherwise.
                ToolbarSpacer(.flexible)
                if state.available {
                    // The Server's ways to models its list doesn't offer.
                    if state.section == .server && state.launched && state.blocker == nil {
                        ToolbarItem {
                            Button { state.addLocalFromPanel() } label: {
                                Label("Add Model from This Mac…", systemImage: "folder.badge.plus")
                            }
                            .help("Add Model from This Mac…")
                            .disabled(!state.ready)
                        }
                        // "Another" only beside the suggested models.
                        let download = state.catalog.suggestsForThisMac ? String(localized: "Download Another Model…") : String(localized: "Download a Model…")
                        ToolbarItem {
                            Button { state.downloadSheet = .model } label: {
                                Label(download, systemImage: "arrow.down.circle")
                            }
                            .help(download)
                            .disabled(state.installer.running || !state.ready)
                        }
                    }
                    ToolbarItem {
                        Button { state.toggleDrawer() } label: {
                            Label("Terminal and Logs", systemImage: "terminal")
                        }
                        .help(state.showsDrawer ? "Hide Terminal and Logs (⌘J)" : "Show Terminal and Logs (⌘J)")
                    }
                    if !state.showsSidebar {
                        ToolbarItem { ServerButton() }
                            .sharedBackgroundVisibility(.hidden)
                    }
                }
            }
            .onChange(of: state.announcement) { _, announcement in
                AccessibilityNotification.Announcement(announcement).post()
            }
            .onAppear {
                state.transcript.page.load()
                state.windowShows = true
            }
            .onDisappear { state.windowShows = false }
    }

    @ViewBuilder private var content: some View {
        if let blocker = state.blocker {
            ContentUnavailableView(blocker.title, systemImage: blocker.symbol, description: Text(blocker.message))
        } else if !state.launched {
            VStack(spacing: zoomed(10)) {
                ProgressView().controlSize(.small)
                if let wait = state.launchWait {
                    Text(wait).font(.appCallout).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            WithSidebar(width: navigationWidth) {
                NavigationSidebar()
            } content: {
                Group {
                    switch state.section {
                    case .server: ServerView()
                    case .chat: ChatScreen()
                    }
                }
                .background(Color.contentSurface)
            }
        }
    }
}

/// Saving can fail while another chat or the Server shows. Keep the warning in the window
/// until every affected file has been saved.
private struct StorageNotice: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if let message {
            Divider()
            HStack {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .lineLimit(3)
                    .help(message)
                Spacer()
                Button("Try Again") {
                    state.draft.retrySaving()
                    state.chats.retrySaving()
                }
            }
            .font(.appCallout)
            .padding(zoomed(12))
        }
    }

    private var message: String? {
        if let problem = state.draft.readProblem {
            return String(localized: "Splash couldn’t read your drafts. New drafts won’t be saved. \(problem)")
        }
        if let problem = state.chats.saveProblem ?? state.draft.saveProblem {
            return String(localized: "Some chats or drafts couldn’t be saved. \(problem)")
        }
        return nil
    }
}

extension View {
    /// The line under the toolbar, over the top of a page that ends there.
    func toolbarLine() -> some View {
        overlay(alignment: .top) { ToolbarLine() }
    }
}

private struct ToolbarLine: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle().fill(.separator).frame(height: 1 / displayScale)
    }
}

/// Takes the space it's offered without asking its content.
struct Offered: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }

    // None of its own, or they would be looked for in its content.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? { nil }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
}

/// Segments in a well, the picked one on a pill that slides to the next picked: the drawer's switch. None is picked while `selected` is none of theirs.
struct Segments<Value: Hashable>: View {
    struct Segment {
        let title: String
        let value: Value
    }

    let selected: Value
    let pick: (Value) -> Void
    let segments: [Segment]
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var pill

    var body: some View {
        HStack(spacing: zoomed(2)) {
            ForEach(segments, id: \.value) { segment in
                let picked = segment.value == selected
                Button { pick(segment.value) } label: {
                    Text(segment.title)
                        .font(.appSubheadline.weight(.medium))
                        .foregroundStyle(picked ? .primary : .secondary)
                        .padding(.horizontal, zoomed(11))
                        .frame(height: zoomed(24))
                        .background {
                            if picked {
                                Capsule.pill(colorScheme)
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(HoverStyle(padding: EdgeInsets(), shape: AnyShape(.capsule)))
                .accessibilityAddTraits(picked ? .isSelected : [])
            }
        }
        .padding(zoomed(2))
        .background(Capsule.track(colorScheme))
        .animation(Motion.settle, value: selected)
    }
}

/// The widths of the window's columns before its content: the sidebar's and the chat list's, the
/// points of their dividers not included.
@MainActor var navigationWidth: CGFloat { zoomed(247) }
@MainActor var chatListWidth: CGFloat { zoomed(320) }
/// From the window's leading edge to the divider before the Chat's content, both columns shown.
@MainActor var sidebarWidth: CGFloat { navigationWidth + 1 + chatListWidth }

/// The window's least width: the two columns, and 500 points for the content beside them.
@MainActor var leastWindowWidth: CGFloat { zoomed(1070) }

/// The height of the window's toolbar, where a column's title stands.
let toolbarHeight: CGFloat = 52

/// The window's least size under its toolbar: the design's at the size drawn, and no more than a
/// screen of `room` has: at 125% the design's width is 1338 points, past a 1280-point screen.
@MainActor
func leastWindowSize(on room: CGSize?) -> CGSize {
    let design = CGSize(width: leastWindowWidth, height: zoomed(600))
    guard let room else { return design }
    return CGSize(width: min(design.width, room.width), height: min(design.height, room.height - toolbarHeight))
}

/// The main window's transparent toolbar extends over the content. Its flexible space and
/// the padding before a chat title can take a double click without zooming the window.
@MainActor
enum Titlebar {
    protocol Background {}
    enum Action { case zoom, minimize, system }

    static func action(_ preference: String?, legacyMinimize: Bool) -> Action {
        switch preference {
        case "Fill", "Maximize": .zoom
        case "Minimize": .minimize
        case nil: legacyMinimize ? .minimize : .zoom
        default: .system
        }
    }

    /// Leave single clicks, dragging, window buttons, toolbar controls and sheets to AppKit.
    static func handles(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.type == .leftMouseDown, event.clickCount == 2, event.window === window,
              event.modifierFlags.intersection([.control, .command, .option, .shift]).isEmpty,
              window.styleMask.contains(.resizable), !window.styleMask.contains(.fullScreen), !window.inLiveResize,
              window.attachedSheet == nil, let toolbar = window.toolbar, toolbar.isVisible, !toolbar.customizationPaletteIsRunning,
              let frame = window.contentView?.superview else { return false }
        let point = event.locationInWindow
        // AppKit hits the frame itself on resize edges and corners, including the parts
        // beside the toolbar. Let it decide the border width for this window and screen.
        guard point.y > window.contentLayoutRect.maxY, point.y < window.frame.height,
              let hit = frame.hitTest(frame.convert(point, from: nil)),
              hit !== frame, hit.mouseDownCanMoveWindow, !(hit is NSControl) else { return false }
        // The title's measuring view is exposed only where there is no menu over it.
        if hit is Background { return true }
        for item in toolbar.visibleItems ?? [] {
            if let view = item.view, view.convert(view.bounds, to: nil).contains(point) { return false }
        }
        return true
    }
}

/// Tells the room on the main window's screen and handles its title bar while attached.
private struct MainWindow: NSViewRepresentable {
    let report: @MainActor (CGSize?) -> Void

    func makeNSView(context: Context) -> Reader { Reader(report: report) }

    func updateNSView(_ reader: Reader, context: Context) { reader.report = report }

    final class Reader: NSView {
        var report: @MainActor (CGSize?) -> Void
        private var monitor: Any?

        init(report: @escaping @MainActor (CGSize?) -> Void) {
            self.report = report
            super.init(frame: .zero)
            // Observers by selector go as the view does.
            for name in [NSWindow.didChangeScreenNotification, NSApplication.didChangeScreenParametersNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(tell), name: name, object: nil)
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            tell()
            guard let window else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak window] event in
                guard let window, Titlebar.handles(event, in: window) else { return event }
                let defaults = UserDefaults.standard
                switch Titlebar.action(defaults.string(forKey: "AppleActionOnDoubleClick"),
                                       legacyMinimize: defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick")) {
                case .zoom: window.performZoom(nil)
                case .minimize: window.performMiniaturize(nil)
                case .system: return event
                }
                return nil
            }
        }

        @objc private func tell() {
            let room = window?.screen?.visibleFrame.size
            Task { @MainActor [report] in report(room) }
        }
    }
}

extension View {
    /// `title` in the toolbar's row over the view, which holds nothing of its own there.
    func toolbarTitle(leading: CGFloat = zoomed(18), @ViewBuilder _ title: () -> some View) -> some View {
        overlay(alignment: .topLeading) {
            title()
                .lineLimit(1)
                .padding(.leading, leading)
                .frame(height: toolbarHeight)
                .offset(y: -toolbarHeight)
        }
    }
}

/// A column beside its content, of the window's height, up through the toolbar,
/// that slides away as the toolbar's button and ⌘B hide it. Hidden, it keeps its place in the
/// window at no width, with what was typed in it and how far it scrolled; the keyboard leaves it.
struct WithSidebar<Side: View, Content: View>: View {
    @Environment(AppState.self) private var state
    let width: CGFloat
    @ViewBuilder let side: Side
    @ViewBuilder let content: Content

    var body: some View {
        let shown = state.showsSidebar
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                side.frame(width: width).modifier(GivesKeyboardBack(shown: shown))
                Divider().ignoresSafeArea(edges: .top)
            }
            .frame(width: shown ? nil : 0, alignment: .trailing)
            // Clipped at the window's top, not the toolbar's foot, which a column's surface and
            // title reach past.
            .mask { Rectangle().ignoresSafeArea(edges: .top) }
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
            content
        }
    }
}

extension NSView {
    /// Once the window has given the keyboard to its content, as it does on opening.
    func takeKeyboard() {
        DispatchQueue.main.async { self.window?.makeFirstResponder(self) }
    }
}

/// As the view hides, the keyboard goes from it, or from nowhere, to the Chat's composer; what has it elsewhere keeps it.
struct GivesKeyboardBack: ViewModifier {
    @Environment(AppState.self) private var state
    let shown: Bool
    @State private var anchor = Anchor()

    func body(content: Content) -> some View {
        content
            .background(ViewAnchor { anchor.view = $0 })
            .onChange(of: shown) {
                guard !shown, let view = anchor.view, let window = view.window else { return }
                // Told by its place, to within a point, as the anchor lies behind the view, not around it.
                if let holder = window.firstResponder as? NSView,
                   !view.bounds.insetBy(dx: -1, dy: -1).contains(view.convert(holder.visibleRect, from: holder)) { return }
                window.makeFirstResponder(nil)
                if state.section == .chat { state.draft.focus() }
            }
    }
}

extension AppState {
    func newTerminal() {
        drawer.add(TerminalSession(shell: drawer.shell(), environment: runtime.userEnvironment))
    }

    /// Opened on the terminals, the drawer starts one where there is none.
    func toggleDrawer() {
        showsDrawer.toggle()
        if showsDrawer && drawer.part == .terminal && drawer.terminals.isEmpty { newTerminal() }
    }

    func hideDrawer() {
        showsDrawer = false
    }

    func showDrawer(_ part: Drawer.Part) {
        drawer.part = part
        if part == .terminal && drawer.terminals.isEmpty { newTerminal() }
        showsDrawer = true
    }

    func showLog(_ log: LogSource) {
        drawer.log = log
        showDrawer(.logs)
    }

    func toggleSidebar() {
        withAnimation(Motion.settle) { showsSidebar.toggle() }
    }

    var terminalShows: Bool { showsDrawer && drawer.part == .terminal }
}

/// Hides and shows the sidebar and the chat list, as ⌘B does.
struct SidebarButton: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Button { state.toggleSidebar() } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .contentShape(.circle)
        }
        .buttonStyle(HoverStyle(padding: EdgeInsets(), shape: AnyShape(.circle)))
        .accessibilityLabel(state.showsSidebar ? "Hide Sidebar" : "Show Sidebar")
        .help(state.showsSidebar ? "Hide Sidebar (⌘B)" : "Show Sidebar (⌘B)")
    }
}

extension AppState {
    /// Holds no figure that changes while it shows: the toolbar lays out again at each change of width.
    var serverTitle: String {
        if installer.running {
            return switch installer.work {
            case .removal: String(localized: "Deleting…")
            case .check where installer.progress == nil: String(localized: "Checking…")
            default: String(localized: "Downloading…")
            }
        }
        guard let name = server.model.map(catalog.name(of:)) else { return String(localized: "Server") }
        switch server.phase {
        case .starting, .ready, .stopping: return name
        case .stopped, .failed: return String(localized: "Server")
        }
    }
}

/// The Server, at the toolbar's end while the sidebar is hidden: a light and the model that runs,
/// or the word Server while none does; a spinner while one starts, the download's ring while one
/// comes. It opens the Server, and shows picked while the Server shows.
struct ServerButton: View {
    @Environment(AppState.self) private var state
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let selected = state.section == .server
        Button { state.section = .server } label: {
            HStack(spacing: 7) {
                ServerIndicator(ring: 11, light: 6)
                    .frame(width: 12, height: 12)
                // Cut at its end: a middle cut takes the model's name away.
                Text(state.serverTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 220)
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(selected ? .primary : .secondary)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background {
                if selected { Capsule.pill(colorScheme) }
            }
            .padding(2)
            .background(Capsule.track(colorScheme))
            .contentShape(.capsule)
        }
        .buttonStyle(HoverStyle(padding: EdgeInsets(), shape: AnyShape(.capsule)))
        .animation(Motion.settle, value: selected)
        .help("\(state.downloadStatus ?? state.status) (⌘1)")
        .accessibilityLabel("Server")
        .accessibilityValue(state.downloadStatus ?? state.status)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension Capsule {
    /// The well the drawer's segments and the Server's button sit in.
    static func track(_ scheme: ColorScheme) -> some View {
        Capsule().fill(.primary.opacity(scheme == .dark ? 0.08 : 0.06))
    }

    static func pill(_ scheme: ColorScheme) -> some View {
        Capsule()
            .fill(scheme == .dark ? AnyShapeStyle(.white.opacity(0.16)) : AnyShapeStyle(.white))
            .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
    }
}

struct Light: View {
    var color = Color.splash
    var size = zoomed(6)

    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
    }
}

/// A figure of the engine's, its unit beside it and its caption under it; a dash before there is one.
struct Figure: View {
    let value: String?
    var unit: String?
    let caption: String
    var compact = false
    var help = ""

    var body: some View {
        VStack(alignment: .leading, spacing: zoomed(2)) {
            HStack(alignment: .firstTextBaseline, spacing: zoomed(3)) {
                Text(value ?? "–")
                    .font(.system(size: compact ? zoomed(15) : zoomed(22), weight: .medium))
                    .foregroundStyle(value == nil ? .tertiary : .primary)
                    .monospacedDigit()
                    // A rolling or fading figure is redrawn on the CPU in every frame of its animation.
                    .contentTransition(.identity)
                if let unit, value != nil {
                    Text(unit).font(compact ? .appSubheadline : .appCallout).foregroundStyle(.secondary)
                }
            }
            Text(caption).font(.appSubheadline).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .help(help)
    }
}

enum Format {
    /// Decimal units, as Finder counts: 120 MB, 6.7 GB, 21 GB.
    static func size(_ bytes: Int64) -> String {
        let gigabytes = Double(bytes) / 1e9
        guard gigabytes >= 1 else { return bytes.formatted(.byteCount(style: .file)) }
        return "\(gigabytes.formatted(.number.precision(.fractionLength(gigabytes < 10 ? 1 : 0)))) GB"
    }

    static func gigabytes(_ count: Int) -> Int64 { Int64(count) * 1_000_000_000 }

    /// Binary units, as Apple sells a Mac's memory: 512 MB, 16 GB for 16 GiB.
    static func memory(_ bytes: Int64) -> String {
        let gigabytes = Double(bytes) / Double(1 << 30)
        guard gigabytes >= 1 else { return bytes.formatted(.byteCount(style: .memory)) }
        return "\(gigabytes.formatted(.number.precision(.fractionLength(0...1)))) GB"
    }

    static func count(_ value: Int) -> String {
        value.formatted(.number.notation(.compactName))
    }

    static func whole(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)))
    }

    /// A time to first token, and its unit: 136 ms, or 1.4 s.
    static func latency(_ duration: Duration) -> (String, String) {
        // Rounded first, so that 999.7 ms reads 1.0 s.
        let milliseconds = (Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15).rounded()
        return milliseconds < 1000 ? (whole(milliseconds), String(localized: "ms"))
            : ((milliseconds / 1000).formatted(.number.precision(.fractionLength(1))), String(localized: "s"))
    }

    /// Splits what `size` and `memory` say: 4.3 and GB.
    static func parts(_ text: String) -> (String, String?) {
        guard let space = text.lastIndex(of: " ") else { return (text, nil) }
        return (String(text[..<space]), String(text[text.index(after: space)...]))
    }

    /// 9.8s, 24s, 1m 24s.
    static func seconds(_ seconds: Double) -> String {
        // Rounded first, so that 9.96 s reads 10s.
        let tenths = (seconds * 10).rounded() / 10
        if tenths < 10 { return String(localized: "\(tenths.formatted(.number.precision(.fractionLength(1))))s") }
        let whole = Int(seconds.rounded())
        return whole < 60 ? String(localized: "\(whole)s") : String(localized: "\(whole / 60)m \(whole % 60)s")
    }
}
