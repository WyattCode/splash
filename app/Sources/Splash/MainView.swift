import SwiftUI

/// The main window: the sidebar, and beside it the Chat or the Server, as the sidebar picks; it
/// opens on the Server, as the app starts models.
struct MainView: View {
    @Environment(AppState.self) private var state
    /// The room on the window's screen; nil while it is on none.
    @State private var screen: CGSize?

    var body: some View {
        // The window works out its least size from its content: the frame's minimum alone, without
        // laying either screen out for it on every change.
        Offered {
            WithDrawer {
                // A change of what the server is at changes both screens as one: what comes and
                // goes with it fades, what is beside it moves along, in the Server's rows and bar
                // and the composer's controls alike. The toolbar and the drawer stay as they are.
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
            // No band of its own behind the toolbar, which the window puts there once a transcript
            // scrolls under it, over the sidebar too: the sidebar runs up to the window's top. A
            // page that scrolls ends at the toolbar instead, under its line (`toolbarLine`), so
            // that nothing it scrolls reads through the toolbar's controls.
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
            // The Chat's page loads with the window, so that the Chat shows at once; while the window
            // is open, the server's status is asked often (`AppState.windowShows`).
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
    /// The line under the window's toolbar, over the top of a page that scrolls and ends there: the
    /// line the window draws over a scroll view that reaches under its toolbar, which no page does
    /// (`MainView`).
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

/// Takes the space it's offered without asking its content, as a shape does.
struct Offered: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }

    // No alignment guides of its own either, which would otherwise be looked for in its content.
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
        // The pill slides; what it picks changes at once.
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
    @FocusState private var focused: Bool
    let width: CGFloat
    @ViewBuilder let side: Side
    @ViewBuilder let content: Content

    var body: some View {
        let shown = state.showsSidebar
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                side.frame(width: width)
                // Up through the toolbar, as far as the sidebar's background goes.
                Divider().ignoresSafeArea(edges: .top)
            }
            .focused($focused)
            // Slides out at its leading edge as its column narrows.
            .frame(width: shown ? nil : 0, alignment: .trailing)
            // Clipped at the window's top, not the toolbar's foot, which a column's surface and
            // title reach past.
            .mask { Rectangle().ignoresSafeArea(edges: .top) }
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
            content
        }
        .onChange(of: shown) {
            if !shown {
                focused = false
                state.returnKeyboard()
            }
        }
    }
}

extension AppState {
    /// A terminal in the home folder.
    func newTerminal() {
        drawer.add(TerminalSession(shell: drawer.shell(), environment: runtime.userEnvironment))
    }

    /// Opens or closes the drawer, which slides (`WithDrawer`); opened on the terminals, it starts one
    /// where there is none.
    func toggleDrawer() {
        showsDrawer.toggle()
        if showsDrawer && drawer.part == .terminal && drawer.terminals.isEmpty { newTerminal() }
    }

    /// Closes the drawer.
    func hideDrawer() {
        showsDrawer = false
    }

    /// Opens the drawer on `part`.
    func showDrawer(_ part: Drawer.Part) {
        drawer.part = part
        if part == .terminal && drawer.terminals.isEmpty { newTerminal() }
        showsDrawer = true
    }

    /// Opens the drawer on `log`.
    func showLog(_ log: LogSource) {
        drawer.log = log
        showDrawer(.logs)
    }

    /// Hides the sidebar shown, or shows the one hidden, sliding.
    func toggleSidebar() {
        withAnimation(Motion.settle) { showsSidebar.toggle() }
    }

    /// Whether the drawer shows one of its terminals, which has the keyboard.
    var terminalShows: Bool { showsDrawer && drawer.part == .terminal }

    /// Gives the keyboard to the Chat's composer as what had it hides: the drawer, its last
    /// terminal, the sidebar. The Server has nothing to type into; its window keeps it.
    func returnKeyboard() {
        if section == .chat { draft.focus() }
    }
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
    /// The Server button's title: the model's name while one starts, runs or stops, the word
    /// Server while none does, Downloading while a download comes. It names the model without the
    /// variant that tells installed variants apart, which the button's help and the Server give,
    /// so the toolbar stays short. It holds no figure that changes
    /// while it shows, as a step, a speed or a percentage would: the toolbar lays its items out
    /// again at each change of its width, and moves the buttons beside it. The indicator shows a
    /// start and a download's progress; the button's help says the step and the percentage, the
    /// Server and the menu bar's panel the speed.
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
                // Cut at its end: a name cut in its middle keeps its first and last words and cuts
                // the model away ("DeepSeek-…-4bit-DWQ").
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

    /// The pill under what is picked.
    static func pill(_ scheme: ColorScheme) -> some View {
        Capsule()
            .fill(scheme == .dark ? AnyShapeStyle(.white.opacity(0.16)) : AnyShapeStyle(.white))
            .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
    }
}

/// The Server button's light: the mark's color while a model runs, fainter while it sleeps, red
/// where it failed, gray while none runs.
struct Light: View {
    var color = Color.splash
    var size = zoomed(6)

    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
    }
}

/// A figure of the engine's: its value large, its unit beside it, what it is under it; a dash
/// before there is one. The value changes in place.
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
                    // In place: a rolling or fading figure is redrawn on the CPU in every frame
                    // of its animation, some 35 frames a poll.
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
    /// Decimal units, as Finder counts: 120 MB, 6.7 GB, 21 GB. Whole GB from 10 GB up, so a
    /// model's size reads the same everywhere.
    static func size(_ bytes: Int64) -> String {
        let gigabytes = Double(bytes) / 1e9
        guard gigabytes >= 1 else { return bytes.formatted(.byteCount(style: .file)) }
        return "\(gigabytes.formatted(.number.precision(.fractionLength(gigabytes < 10 ? 1 : 0)))) GB"
    }

    static func gigabytes(_ count: Int) -> Int64 { Int64(count) * 1_000_000_000 }

    /// Memory in binary units, as Apple sells a Mac's and the memory limit counts it: 512 MB,
    /// 16 GB for 16 GiB, 17.2 GB.
    static func memory(_ bytes: Int64) -> String {
        let gigabytes = Double(bytes) / Double(1 << 30)
        guard gigabytes >= 1 else { return bytes.formatted(.byteCount(style: .memory)) }
        return "\(gigabytes.formatted(.number.precision(.fractionLength(0...1)))) GB"
    }

    /// A count in a few figures: 950, 12K, 3.4M.
    static func count(_ value: Int) -> String {
        value.formatted(.number.notation(.compactName))
    }

    /// A figure with no fraction: 37, 1,204.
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

    /// A figure and its unit, as `size` and `memory` say it: 4.3 and GB.
    static func parts(_ text: String) -> (String, String?) {
        guard let space = text.lastIndex(of: " ") else { return (text, nil) }
        return (String(text[..<space]), String(text[text.index(after: space)...]))
    }

    /// A while, as the chat says it: 9.8s, 24s, 1m 24s.
    static func seconds(_ seconds: Double) -> String {
        // Rounded first, so that 9.96 s reads 10s.
        let tenths = (seconds * 10).rounded() / 10
        if tenths < 10 { return String(localized: "\(tenths.formatted(.number.precision(.fractionLength(1))))s") }
        let whole = Int(seconds.rounded())
        return whole < 60 ? String(localized: "\(whole)s") : String(localized: "\(whole / 60)m \(whole % 60)s")
    }
}
