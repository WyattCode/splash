import SwiftUI

/// How a model starts: the `splash serve` options of `LaunchOption.all` the model picked can use,
/// in one card, closed to one row that says the main ones' values; opened, the main ones first and
/// the others under Advanced, a short list of groups below them in the same card. Which groups are
/// open belongs to this screen, not to the model's settings. Each option is on Auto or the server's
/// own default until changed; a change applies the next time a model starts.
struct LaunchOptions: View {
    @Environment(AppState.self) private var state
    @State var advanced = false
    @State var expanded: Set<LaunchOption.Section> = []
    @State var more = false
    /// One unfolding at a time, including the groups and More sampling options.
    @State var row = ScrollTarget()

    var body: some View {
        let family = state.family(of: state.selection)
        // Open with Advanced, which is in it.
        let open = state.showsLaunchOptions || advanced
        // What the model running pays in context for answering more requests at once than four.
        let cost = state.server.phase == .ready ? state.server.lanesCost : nil
        let groups = Self.groups(for: family, settings: state.options)
        let modified = groups.reduce(0) { $0 + $1.count }
        GroupedSection {
            DisclosureRow(title: LaunchOption.Section.main.title, open: Binding(get: { open }, set: { shows in
                state.showsLaunchOptions = shows
                if !shows { advanced = false }
            }), detail: open ? nil : Self.summary(state.options, for: family),
                          count: open ? 0 : modified, counted: Self.modifiedInAdvanced(modified))
                // On the title's line, so that it takes no height of its own. It goes at once as the
                // card closes, and comes once the summary whose place it takes has gone.
                .overlay(alignment: .trailing) { if open { restoreDefaults(family).transition(Motion.comingAndGoing) } }
            if open {
                // Uncovered on their own only over the note, which moves down under them; with nothing
                // moving there, the card's foot uncovers them with what follows. Clipped on their own
                // then, they left the card's foot a row ahead of what it showed.
                Fold(pushes: cost != nil) { ForEach(Self.options(.main, for: family)) { OptionRow(option: $0, family: family) } }
            } else {
                // Closed, the card still says what the options' rows would warn of.
                ForEach(Self.warnings(state.options, for: family), id: \.self) { OptionWarning(text: $0) }
            }
            if let cost {
                LanesCostNote(cost: cost)
            }
            // How many requests the model running's memory runs at once, where fewer than its limit.
            if state.server.phase == .ready, let concurrency = state.server.concurrency {
                ConcurrencyNote(concurrency: concurrency)
            }
            if open {
                Fold {
                    DisclosureRow(title: String(localized: "Advanced"), open: row.disclosure($advanced) { row.view },
                                  count: modified)
                        .background(ViewAnchor { row.view = $0 })
                    if advanced {
                        Fold {
                            ForEach(groups) { group in
                                let section = group.id
                                let open = Binding(get: { expanded.contains(section) }, set: { show in
                                    if show { expanded.insert(section) } else { expanded.remove(section) }
                                })
                                OptionDisclosure(title: section.title, open: open, hint: group.preview, count: group.count, scroll: row)
                                    .padding(.leading, zoomed(14))
                                if open.wrappedValue {
                                    Fold {
                                        ForEach(group.rows) { option in
                                            if option.flag == "--sampling-default" {
                                                SamplingRows(family: family, more: $more, scroll: row)
                                            } else if let cache = group.fileCache(for: option) {
                                                VStack(alignment: .leading, spacing: zoomed(12)) {
                                                    OptionRow(option: option, family: family)
                                                    OptionRow(option: cache, family: family)
                                                        .environment(\.optionRowShortTitle, String(localized: "File cache"))
                                                        .padding(.leading, zoomed(18))
                                                }
                                                .padding(.leading, zoomed(42))
                                            } else {
                                                OptionRow(option: option, family: family).padding(.leading, zoomed(42))
                                            }
                                        }
                                    }
                                }
                                // A disabled disk cache matters even with its controls collapsed.
                                if section == .cache, state.server.phase == .ready, let off = state.server.cacheOff {
                                    CacheOffNote(reason: off).padding(.leading, zoomed(42))
                                }
                            }
                        }
                    }
                }
            }
        }
        // Two points SwiftUI moves frame by frame, at the card's top and its foot, which the options
        // Advanced opens push down, and the card's height as laid out: the scroll to the options
        // goes as far as the foot has gone toward where the layout puts it.
        .background(alignment: .top) { ViewAnchor { row.top = $0 }.frame(width: 1, height: 1) }
        .background(alignment: .bottom) { ViewAnchor { row.pushed = $0 }.frame(width: 1, height: 1) }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { row.height = $0 }
    }

    /// Restore Defaults, for the options the card shows. Laid out while hidden; it shows within
    /// `settle` and goes at once.
    private func restoreDefaults(_ family: ModelFamily) -> some View {
        let defaults = state.options.defaults(for: family)
        let changed = state.options != defaults
        return Button("Restore Defaults") { state.options = defaults }
            .buttonStyle(.hover)
            .foregroundStyle(.tint)
            .font(.appCallout)
            .opacity(changed ? 1 : 0)
            .animation(changed ? Motion.settle : nil, value: changed)
            .disabled(!changed)
            .accessibilityHidden(!changed)
    }

    /// What the closed card says: the first three main options of a model of `family` and what it
    /// starts on for each with `settings`, then each other main option set.
    static func summary(_ settings: ServeSettings, for family: ModelFamily) -> String {
        options(.main, for: family).enumerated().compactMap { index, option -> String? in
            // A value the model refuses is not what it starts on.
            let set = settings[option.flag].flatMap { family.refusal(option.flag, $0) == nil ? $0 : nil }
            guard index < 3 || set != nil else { return nil }
            var value = option.standard(for: family)
            if let set {
                switch option.kind {
                case .choice(_, let choices, let custom): value = choices.first { $0.value == set }?.title ?? custom?.title(set) ?? set
                case .toggle(let on): value = on ? String(localized: "On") : String(localized: "Off")
                default: value = set
                }
            }
            return "\(option.title) \(value)"
        }
        .joined(separator: " · ")
    }

    /// What the closed card says of the `count` settings saved under Advanced, which its summary
    /// of the main options leaves out.
    static func modifiedInAdvanced(_ count: Int) -> String {
        String(localized: "\(count) modified in Advanced")
    }

    /// What `option`'s row warns of with `settings` on a model of `family`, if anything.
    static func warning(_ option: LaunchOption, _ settings: ServeSettings, for family: ModelFamily) -> String? {
        option.warning(settings)
            ?? settings[option.flag].flatMap { family.refusal(option.flag, $0) ?? family.caution(option.flag, $0) }
    }

    /// What the rows of the main options warn of.
    static func warnings(_ settings: ServeSettings, for family: ModelFamily) -> [String] {
        options(.main, for: family).compactMap { warning($0, settings, for: family) }
    }

    /// The options of `section` the models of `family` can use.
    nonisolated static func options(_ section: LaunchOption.Section, for family: ModelFamily) -> [LaunchOption] {
        LaunchOption.all.filter { $0.section == section && family.uses($0.flag) }
    }

    struct OptionGroup: Identifiable {
        let id: LaunchOption.Section
        let options: [LaunchOption]
        let count: Int

        // A file cache shares its source's row but keeps its own saved value and badge count.
        private static let fileCaches = ["--expert-memory": "--expert-file-cache", "--ple-memory": "--ple-file-cache"]

        var rows: [LaunchOption] {
            options.filter { !Self.fileCaches.values.contains($0.flag) }
        }

        func fileCache(for option: LaunchOption) -> LaunchOption? {
            guard let flag = Self.fileCaches[option.flag] else { return nil }
            return options.first { $0.flag == flag }
        }

        // Use terms that help locate a control without repeating the full row labels.
        var preview: String? {
            switch id {
            case .main: nil
            case .memory: options.contains { $0.flag == "--expert-memory" } ? String(localized: "KV cache · Experts") : String(localized: "KV cache")
            case .cache: String(localized: "Size · Checkpoints")
            case .inference: options.contains { $0.flag == "--loop-adapter" } ? String(localized: "Loop · Precision") : String(localized: "Precision · Repeatability")
            case .network: String(localized: "Port · API key")
            case .api: options.contains { $0.flag == "--default-reasoning-effort" } ? String(localized: "Thinking · Sampling") : String(localized: "Aliases · Sampling")
            case .requests: String(localized: "Queue · Timeouts")
            }
        }
    }

    /// Count saved fields that Restore Defaults clears for this family. Sampling stores
    /// several fields together. The API key lives separately and is never reset here.
    nonisolated static func groups(for family: ModelFamily, settings: ServeSettings) -> [OptionGroup] {
        LaunchOption.Section.allCases.dropFirst().compactMap { section in
            let items = options(section, for: family)
            guard !items.isEmpty else { return nil }
            let count = items.reduce(0) { total, option in
                guard let value = settings[option.flag] else { return total }
                return total + (option.flag == "--sampling-default" ? Sampling.values(value).count : 1)
            }
            return OptionGroup(id: section, options: items, count: count)
        }
    }
}

/// Share one scroll animation across disclosures. A new click takes over immediately.
private struct OptionDisclosure: View {
    let title: String
    @Binding var open: Bool
    var hint: String?
    let count: Int
    let scroll: ScrollTarget
    private final class Anchor { weak var view: NSView? }
    @State private var anchor = Anchor()

    var body: some View {
        DisclosureRow(title: title, open: scroll.disclosure($open) { anchor.view }, hint: hint, count: count)
            .fontWeight(.medium)
            .frame(height: Grouped.line)
            .accessibilityIdentifier("launch." + title)
            .background(ViewAnchor { anchor.view = $0 })
    }
}

extension EnvironmentValues {
    /// An indented control can omit the parent name visually. VoiceOver keeps the full title.
    @Entry var optionRowShortTitle: String?
    /// Whether the pointer is over the launch option's row the view is in (OptionRow).
    @Entry var optionRowHovered = false
    /// Matches the group's count, including saved fields that are temporarily disabled.
    @Entry var optionRowModified = false
    /// What the launch option of the row the view is in lacks to apply, while it doesn't
    /// (`LaunchOption.lacks`).
    @Entry var optionRowNeeds: String?
}

/// What a launch option's value warns of.
private struct OptionWarning: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.appCallout)
            .foregroundStyle(.secondary)
            .symbolRenderingMode(.multicolor)
    }
}

/// What the server running pays in context for a concurrency limit past four.
private struct LanesCostNote: View {
    let cost: Server.LanesCost

    var body: some View {
        Label("The model running answers \(cost.lanes) requests at once, which leaves \(ContextLength.title(cost.context)) of context; 4 would leave \(ContextLength.title(cost.defaultContext)).",
              systemImage: "info.circle")
            .font(.appCallout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// How many requests the server running's memory runs at once at typical contexts, where that is
/// fewer than its concurrency limit: the most to set for the model on this Mac.
private struct ConcurrencyNote: View {
    let concurrency: Server.Concurrency

    var body: some View {
        // A report names a context wherever it names any (`Server.report`); one that names none has
        // nothing to say.
        if let first = concurrency.typical.first {
            let tokens = first.context / 1024
            let held = [first.requests == 1 ? String(localized: "1 request of \(tokens)K tokens at once")
                                             : String(localized: "\(first.requests) requests of \(tokens)K tokens at once")]
                + concurrency.typical.dropFirst().map { String(localized: "\($0.requests) of \($0.context / 1024)K") }
            Label("This Mac’s memory holds \(held.formatted(.list(type: .and))), of the \(concurrency.lanes) requests the model running may answer; more wait for memory.",
                  systemImage: "info.circle")
                .font(.appCallout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Why the server running has the SSD cache off though its options asked for one, in the
/// engine's words, as on a disk with too little room beyond the space it keeps free.
private struct CacheOffNote: View {
    let reason: String

    var body: some View {
        Label("The model running has the SSD cache off: \(reason).", systemImage: "exclamationmark.triangle.fill")
            .font(.appCallout)
            .foregroundStyle(.secondary)
            .symbolRenderingMode(.multicolor)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An option's name, with an info button that shows what it does, and what it needs while it is
/// dimmed: the one place its explanation shows. The button appears while the pointer is over the
/// option's row, its explanation is open or it has the keyboard's focus, so the card stays as plain
/// as a list of names; VoiceOver and the keyboard reach it always.
private struct OptionLabel: View {
    let title: String
    let help: String
    @Environment(\.optionRowShortTitle) private var shortTitle
    @Environment(\.optionRowHovered) private var hovered
    @Environment(\.optionRowModified) private var modified
    @Environment(\.optionRowNeeds) private var needs
    @State private var shown = false
    @FocusState private var focused: Bool

    var body: some View {
        let visible = hovered || shown || focused
        HStack(spacing: zoomed(4)) {
            Group {
                if let shortTitle {
                    Text(shortTitle).font(.appCallout).foregroundStyle(.secondary)
                } else {
                    Text(title)
                }
            }
            .accessibilityLabel(modified ? String(localized: "\(title), modified") : title)
            if modified {
                Circle()
                    .fill(.tint)
                    .frame(width: zoomed(6), height: zoomed(6))
                    .help("Restore Defaults clears this saved setting.")
                    .accessibilityHidden(true)
            }
            Button { shown.toggle() } label: {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .focused($focused)
            .opacity(visible ? 1 : 0)
            .animation(Motion.quick, value: visible)
            // A dimmed option still says what it does, and what it needs to apply.
            .environment(\.isEnabled, true)
            .accessibilityLabel("About \(title)")
            .popover(isPresented: $shown, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: zoomed(6)) {
                    Text(help)
                    if let needs { Text(needs).foregroundStyle(.secondary) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: zoomed(280), alignment: .leading)
                .padding(zoomed(12))
            }
        }
    }
}

/// A row of a value control labeled with its option's name and info button (OptionLabel).
private struct OptionLabeled<Content: View>: View {
    let title: String
    let help: String
    @ViewBuilder let content: Content

    var body: some View {
        LabeledContent {
            content
        } label: {
            OptionLabel(title: title, help: help)
        }
    }
}

/// The sampling settings, a field each for what requests that set none get: temperature, top P and
/// top K, whose empty fields show what the model picked uses, and the others under More sampling options.
private struct SamplingRows: View {
    let family: ModelFamily
    @Binding var more: Bool
    let scroll: ScrollTarget
    @Environment(AppState.self) private var state

    var body: some View {
        let values = Sampling.values(state.options["--sampling-default"])
        ForEach(Sampling.main) { row($0).padding(.leading, zoomed(42)) }
        OptionDisclosure(title: String(localized: "More sampling options"), open: $more,
                         count: Sampling.more.count { values[$0.name] != nil }, scroll: scroll)
            .padding(.leading, zoomed(42))
        if more {
            Fold { ForEach(Sampling.more) { row($0).padding(.leading, zoomed(56)) } }
        }
    }

    private func row(_ setting: Sampling.Setting) -> some View {
        let field = LaunchOption.Value(prompt: Sampling.placeholder(setting, family), message: setting.message,
                                       parse: { Sampling.parse(setting, $0) })
        return OptionRow(option: LaunchOption(flag: "--sampling-default", title: setting.title, help: setting.help, section: .api,
                                              kind: .text(field, list: false)),
                         family: family, part: setting)
    }
}

/// One launch option, with the control its kind takes; dimmed where the others leave it no effect,
/// a switch then off, and with what to beware of under it: why the model picked doesn't take the
/// value kept, too, or that YaRN stretches its window to the value.
private struct OptionRow: View {
    @Environment(AppState.self) private var state
    let option: LaunchOption
    /// The family of the model the options are for.
    let family: ModelFamily
    /// The part of the option's value the row sets, where it sets a part (a sampling setting);
    /// nil for the whole value.
    var part: Sampling.Setting?
    @State private var hovered = false

    var body: some View {
        @Bindable var state = state
        let whole = Binding(get: { state.options[option.flag] }, set: { state.options[option.flag] = $0 })
        let value = part.map { part in
            Binding(get: { Sampling.values(whole.wrappedValue)[part.name] },
                    set: { new in
                        var values = Sampling.values(whole.wrappedValue)
                        values[part.name] = new
                        whole.wrappedValue = Sampling.stored(values)
                    })
        } ?? whole
        let applies = option.applies(state.options)
        let takes = { family.takes(option.flag, $0) }
        VStack(alignment: .leading, spacing: zoomed(6)) {
            Group {
                switch option.kind {
                case .toggle(let on):
                    Toggle(isOn: Binding(get: { applies && (value.wrappedValue == "true") == on },
                                         set: { value.wrappedValue = $0 == on ? "true" : nil })) {
                        OptionLabel(title: option.title, help: option.help)
                    }
                case .choice(_, _, let custom):
                    // A value kept that is the family's default is the menu's default item.
                    let chosen = Binding(get: { value.wrappedValue == family.standard(option.flag) ? nil : value.wrappedValue },
                                         set: { value.wrappedValue = $0 })
                    ChoicePicker(title: option.title, help: option.help, standard: option.standard(for: family),
                                 standardAt: family.standardIndex(option.flag), choices: option.choices(for: family), custom: custom,
                                 family: family, takes: takes, value: chosen)
                case .text(let custom, _):
                    TextRow(title: option.title, help: option.help, custom: custom, takes: takes, value: value)
                case .folder:
                    FolderRow(title: option.title, help: option.help, value: value)
                case .secret:
                    TextRow(title: option.title, help: option.help, custom: LaunchOption.Value(prompt: String(localized: "None"), message: "", parse: { $0.isEmpty ? nil : $0 }),
                            takes: takes, secure: true, value: $state.options.apiKey, left: state.keepKey)
                        .disabled(state.keyProblem != nil)
                }
            }
            .disabled(!applies)
            .environment(\.optionRowHovered, hovered)
            .environment(\.optionRowModified, value.wrappedValue != nil)
            .environment(\.optionRowNeeds, option.lacks(state.options))
            .contentShape(.rect)
            .onHover { hovered = $0 }
            // Its value changes at once, as a control's does: animated with the page, the value
            // before and the value chosen cross-faded in the field, one over the other. The control
            // moves with the page as one (`geometryGroup`), laid out in it at once.
            .transaction { $0.animation = nil }
            .geometryGroup()
            if let warning = LaunchOptions.warning(option, state.options, for: family) {
                // As a row of the page comes and goes, a warning in place of another too: it faded
                // in over the rows moving down to make room for it, and out under those moving up
                // into its place.
                OptionWarning(text: warning)
                    .id(warning)
                    .transition(Motion.comingAndGoing)
            }
        }
    }
}

/// A menu of the server's default, the choices, the value set, dimmed where the model picked doesn't
/// take it, and Custom… to type another, which asks for it in the words for a model of `family`
/// and takes only one it `takes`.
private struct ChoicePicker: View {
    @Environment(\.optionRowShortTitle) private var shortTitle
    let title: String
    let help: String
    let standard: String
    /// Where the default stands among the choices: first, unless the choices have an order of
    /// their own that it belongs in.
    var standardAt = 0
    let choices: [(value: String, title: String)]
    let custom: LaunchOption.Value?
    let family: ModelFamily
    let takes: (String) -> Bool
    @Binding var value: String?
    @State private var typing = false

    /// The items' IDs of the default and of Custom…, which are no values.
    private static let none = "\u{0}default", other = "\u{0}custom"

    var body: some View {
        // A value typed in before, which the choices don't hold.
        let typed = value.flatMap { value in
            choices.contains { $0.value == value } ? nil : custom.map { PopupItem(id: value, title: $0.title(value)) }
        }
        let offered = choices.map { PopupItem(id: $0.value, title: $0.title) }
        let at = min(standardAt, offered.count)
        let items = Array(offered[..<at]) + [PopupItem(id: Self.none, title: standard, badge: String(localized: "Default"))] + Array(offered[at...])
            + [typed].compactMap { $0 }
            + (custom == nil ? [] : [PopupItem(id: Self.other, title: String(localized: "Custom…"), separated: true)])
        OptionLabeled(title: title, help: help) {
            // Its row names it.
            let menu = PopupMenu(items: items, chosen: value ?? Self.none) { choice in
                if choice == Self.other { typing = true } else { value = choice == Self.none ? nil : choice }
            } label: {
                HStack(spacing: zoomed(5)) {
                    Text(items.first { $0.id == (value ?? Self.none) }?.title ?? standard)
                        .foregroundStyle(value.map(takes) == false ? .tertiary : .primary)
                    MenuChevron()
                }
                .optionField()
            }
            .accessibilityLabel(title)
            .accessibilityValue(items.first { $0.id == (value ?? Self.none) }?.title ?? standard)
            if shortTitle == nil {
                menu
            } else {
                menu.controlSize(.small).font(.appCallout)
            }
        }
        .sheet(isPresented: $typing) {
            if let custom {
                CustomValueSheet(title: title, custom: custom, message: custom.message(family), takes: takes,
                                 initial: value.map(custom.text) ?? "") { value = $0 }
            }
        }
    }
}

/// A value typed in a field, hidden for a secret, taken as it is typed once it is one the option
/// and the model picked take, so that Start uses it at once; empty for the default. Text they don't
/// take is ringed, and gives way to the value taken when the field is left.
private struct TextRow: View {
    let title: String
    let help: String
    let custom: LaunchOption.Value
    let takes: (String) -> Bool
    var secure = false
    @Binding var value: String?
    /// What the field's leaving does besides, as an API key's reaching the Keychain.
    var left: () -> Void = {}
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        OptionLabeled(title: title, help: help) {
            Group {
                if secure {
                    SecureField(title, text: $text, prompt: Text(custom.prompt))
                } else {
                    TextField(title, text: $text, prompt: Text(custom.prompt))
                }
            }
            .labelsHidden()
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .focused($focused)
            .onSubmit {
                show()
                left()
            }
            .optionField(focused: focused, invalid: taken(text) == nil)
            .frame(maxWidth: zoomed(220))
        }
        .onAppear(perform: show)
        .onDisappear { if focused { left() } }
        .onChange(of: text) { if let taken = taken(text) { value = taken } }
        // Changed elsewhere, as by Restore Defaults.
        .onChange(of: value) { if taken(text) != .some(value) { show() } }
        .onChange(of: focused) {
            if !focused {
                show()
                left()
            }
        }
    }

    /// The value `text` sets: none for empty text, the value parsed, or nil for text the option or
    /// the model picked doesn't take, which sets nothing.
    private func taken(_ text: String) -> String?? {
        text.trimmingCharacters(in: .whitespaces).isEmpty ? .some(nil) : custom.parse(text).flatMap { takes($0) ? $0 : nil }.map(Optional.some)
    }

    /// Shows the value taken.
    private func show() {
        text = value.map(custom.text) ?? ""
    }
}

/// A folder picked, or the server's default.
private struct FolderRow: View {
    let title: String
    let help: String
    @Binding var value: String?

    var body: some View {
        OptionLabeled(title: title, help: help) {
            HStack {
                Spacer(minLength: 0)
                Text(value.map { URL(filePath: $0).lastPathComponent } ?? String(localized: "Default"))
                    .foregroundStyle(.secondary)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                    .help(value ?? "")
                if value != nil {
                    Button { value = nil } label: { Text("Use Default").optionField() }.buttonStyle(.hoverFlush)
                }
                Button {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.canCreateDirectories = true
                    if panel.runModal() == .OK, let url = panel.url { value = url.path }
                } label: {
                    Text("Choose…").optionField()
                }
                .buttonStyle(.hoverFlush)
            }
        }
    }
}

/// Asks for a value the menu doesn't offer, one the model picked `takes`.
private struct CustomValueSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let custom: LaunchOption.Value
    let message: String
    let takes: (String) -> Bool
    let initial: String
    let set: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                TextField(title, text: $text, prompt: Text(custom.prompt))
                    .labelsHidden()
                    .focused($focused)
                    .onSubmit(done)
            } header: {
                Text(title).font(.appHeadline)
            } footer: {
                Text(message)
            }
        }
        .formStyle(.grouped)
        .frame(width: zoomed(400))
        .onAppear {
            text = initial
            focused = true
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Set", action: done).disabled(value == nil)
            }
        }
    }

    /// The value the text typed sets.
    private var value: String? {
        custom.parse(text).flatMap { takes($0) ? $0 : nil }
    }

    private func done() {
        guard let value else { return }
        set(value)
        dismiss()
    }
}

extension View {
    /// The look the launch options' fields and menus share: a light rounded fill, deeper under the
    /// pointer as `HoverStyle` adds its highlight, and a ring in the accent color while a field is
    /// typed in, in red while it holds what the option doesn't take.
    func optionField(focused: Bool = false, invalid: Bool = false) -> some View {
        padding(.horizontal, zoomed(12))
            .padding(.vertical, zoomed(7))
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: zoomed(10)))
            .overlay {
                RoundedRectangle(cornerRadius: zoomed(10))
                    .strokeBorder(invalid ? AnyShapeStyle(.red.opacity(0.8)) : AnyShapeStyle(.tint.opacity(focused ? 0.8 : 0)), lineWidth: 1.5)
            }
            .animation(Motion.quick, value: focused)
            .animation(Motion.quick, value: invalid)
    }
}
