import SwiftUI
import UniformTypeIdentifiers

/// The width of the Server screen's column.
@MainActor private var column: CGFloat { zoomed(790) }

/// The Server screen, where the window opens: over the page, a card of the model running or picked
/// with what to do next, Start, Stop or Switch; on the page, the models on this Mac to pick from
/// where there are several, how they start, and the suggested ones this Mac can run to download.
/// Models start and change here, from the menu bar's panel (`MenuBarPanel`), from the composer
/// (`EngineSlot`) and from a chat, with the same launch options and by the same rule
/// (`AppState.canStart`).
struct ServerView: View {
    @Environment(AppState.self) private var state
    /// For pictures of the screen: the launch options' Advanced group and the request log open.
    var advanced = false
    /// Whether the page is too short to keep the card over it, as in a low window with the drawer
    /// open: the card then scrolls with the page, which it would leave no room.
    @State private var short = false

    var body: some View {
        let card = !state.installed.isEmpty || state.server.running
        let minimumHeight = zoomed(440)
        GroupedPage(column: column) {
            if card && short { ServerHero() }
            ServerSections(advanced: advanced)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if card && !short {
                ServerHero()
                    .padding(.horizontal, Grouped.margin)
                    .padding(.vertical, zoomed(20))
                    .frame(maxWidth: column)
                    .frame(maxWidth: .infinity)
                    .background(Color.contentSurface)
            }
        }
        // The card, some 220 points, and as much again for the page under it.
        .onGeometryChange(for: Bool.self) { $0.size.height < minimumHeight } action: { short = $0 }
        // Past the toolbar's buttons at the window's start where the sidebar is hidden.
        .toolbarTitle(leading: state.showsSidebar ? zoomed(18) : 128) {
            Text("Models").font(.appHeadline).accessibilityAddTraits(.isHeader)
        }
        .toolbarLine()
        .onAppear { state.refresh() }
        .sheet(item: Bindable(state).downloadSheet) { DownloadSheet(target: $0) }
    }
}

extension AppState {
    /// What is said of the files added to `model`: its vision projector, which Text only leaves out
    /// of the start, its draft, adapter and chat template.
    func fileWords(of model: String) -> [String?] {
        let files = modelFiles[model]
        return [files?.projector.map { _ in settings(for: model).textOnly ? String(localized: "projector off (Text only)")
            : String(localized: "with projector") },
                files?.draft.map { _ in String(localized: "with draft") },
                files?.lora.map { _ in "LoRA" },
                files?.chatTemplate.map { _ in String(localized: "custom template") }]
    }

    /// Asks for model files on this Mac: a GGUF file, or the folder of an MLX or GGUF model.
    func addLocalFromPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.folder] + (UTType(filenameExtension: "gguf").map { [$0] } ?? [])
        panel.prompt = String(localized: "Add")
        panel.message = String(localized: "Choose a GGUF file, or the folder of an MLX or GGUF model.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addLocal(url)
    }
}

/// The sections change shape as one: rows fade in and out, and the rows after them move along.
private struct ServerSections: View {
    @Environment(AppState.self) private var state
    let advanced: Bool

    var body: some View {
        let suggestions = state.catalog.suggestions(memory: Catalog.memory)
        let installedNames = Set(state.installed.map { state.catalog.name(of: $0.id) })
        let incomplete = state.incomplete
        let available = suggestions.filter { variant in
            !installedNames.contains(variant.name) && variant.id != state.installer.model && variant.id != state.arriving
                && !incomplete.contains { $0.id == variant.id }
        }
        let first = state.installed.isEmpty
        let failed = if case .failed = state.server.phase { true } else { false }
        let warming = state.server.phase == .starting && state.server.step == .warming
        // A download of the model the card over the page names shows its progress there.
        let downloadRow = state.installer.running && state.installer.model != ServerHero.model(of: state)
        Group {
            if state.server.phase == .ready {
                // Uncovered and covered as what follows moves: held back until it had room, it left a
                // quarter of the page empty as the model became ready.
                ActivitySection(advanced: advanced)
                    .transition(Motion.unfolding)
            }
            // A model its check for updates is giving its tower or draft says so in the download's row.
            let awaitingVision = state.awaitingVision.filter { $0.id != state.installer.model }
            let awaitingDraft = state.awaitingDraft.filter { $0.id != state.installer.model }
            let plainCacheDeleted = state.server.plainCacheDeleted ?? 0
            if first || failed || state.installer.failure != nil || state.installer.finished != nil
                || downloadRow || state.keyProblem != nil || !awaitingVision.isEmpty || !awaitingDraft.isEmpty
                || plainCacheDeleted > 0 || state.shellCutShort {
                GroupedSection {
                    if let problem = state.keyProblem {
                        NoticeRow(title: String(localized: "Splash can’t use its API key"),
                                  message: String(localized: "The Keychain says: \(problem) Allow Splash to use it, then try again."),
                                  action: (String(localized: "Try Again"), state.retryKey))
                    }
                    if state.shellCutShort {
                        NoticeRow(title: String(localized: "Splash couldn’t read your login shell’s settings"),
                                  message: String(localized: "It took longer than \(Runtime.shellLimit.components.seconds) seconds to start. Splash uses its default folders, and no Hugging Face token or proxy the shell sets. To try again, quit Splash and open it again."),
                                  dismiss: { state.shellCutShort = false })
                    }
                    if case .failed(let message) = state.server.phase, let model = state.server.model {
                        // What its failure says would help: a start that would fit, or, for files on
                        // this Mac Splash can't serve, the start without the projector or draft
                        // chosen for them, else taking them off the list.
                        NoticeRow(title: String(localized: "\(state.displayName(of: model)) ran into a problem"), message: message,
                                  log: .server, dismiss: state.server.dismissFailure,
                                  action: state.server.remedy.map { remedy in (remedy.title, { state.retry(model, with: remedy) }) })
                    }
                    if plainCacheDeleted > 0 {
                        NoticeRow(quietSymbol: "lock", title: String(localized: "Splash deleted \(Format.size(plainCacheDeleted)) of old SSD cache"),
                                  message: String(localized: "Earlier versions kept it unencrypted. Your chats and models are untouched. The next reply in a long chat takes longer once."),
                                  dismiss: state.server.dismissPlainCacheDeleted)
                    }
                    if let failure = state.installer.failure {
                        let name = state.displayName(of: failure.model)
                        switch state.installer.work {
                        case .download:
                            NoticeRow(title: String(localized: "\(name) couldn’t download"), message: failure.message, log: .downloads,
                                      dismiss: state.installer.dismiss,
                                      action: (String(localized: "Download Again"), { state.download(failure.model) }))
                        case .component(let kind, let model):
                            NoticeRow(title: String(localized: "Couldn’t download \(failure.model) for \(state.displayName(of: model))"),
                                      message: failure.message, log: .downloads, dismiss: state.installer.dismiss,
                                      action: state.isInstalled(model) ? (String(localized: "Download Again"), {
                                          state.downloadComponent(kind, repo: failure.model, for: model)
                                      }) : nil)
                        case .check:
                            NoticeRow(title: String(localized: "Splash couldn’t check \(name) for updates"), message: failure.message,
                                      log: .downloads, dismiss: state.installer.dismiss,
                                      action: (String(localized: "Check Again"), { state.checkForUpdates(failure.model) }))
                        case .removal:
                            NoticeRow(title: String(localized: "Splash couldn’t delete \(name)"), message: failure.message, log: .downloads,
                                      dismiss: state.installer.dismiss)
                        }
                    }
                    if let finished = state.installer.finished {
                        FinishedRow(model: finished.model, result: finished.result)
                    }
                    ForEach(awaitingVision) { model in
                        // One download at a time, and the model that runs is updated once stopped.
                        let serving = state.serving(model.id)
                        // Whether these towers read the one an earlier release refused shows once it is inspected.
                        NoticeRow(quietSymbol: "photo", title: String(localized: "\(state.displayName(of: model.id)) is installed text only"),
                                  message: model.refusedTowerSources == nil
                                      ? (serving ? String(localized: "Splash serves its images now. Stop it, then update it to add its vision tower.")
                                          : String(localized: "Splash serves its images now. Update it to add its vision tower."))
                                      : (serving ? String(localized: "Splash reads more vision towers now. Stop it, then update it to check whether it can serve images.")
                                          : String(localized: "Splash reads more vision towers now. Update it to check whether it can serve images.")),
                                  action: serving || !state.ready || state.installer.running
                                      ? nil : (String(localized: "Update"), { state.checkForUpdates(model.id) }))
                    }
                    ForEach(awaitingDraft) { model in
                        let serving = state.serving(model.id)
                        NoticeRow(quietSymbol: "hare", title: String(localized: "\(state.displayName(of: model.id)) uses an older draft"),
                                  message: serving ? String(localized: "Splash has a new draft for it that accepts more tokens a step. Stop it, then update it to download the draft.")
                                      : String(localized: "Splash has a new draft for it that accepts more tokens a step. Update it to download the draft."),
                                  action: serving || !state.ready || state.installer.running
                                      ? nil : (String(localized: "Update"), { state.checkForUpdates(model.id) }))
                    }
                    if downloadRow { DownloadRow() }
                } header: {
                    if first && state.findingCachedModels { findingModels }
                }
            }
            if !first || !incomplete.isEmpty {
                // One model is the card's over the page; several, or any missing its files, are listed.
                if state.installed.count > 1 || !incomplete.isEmpty {
                    GroupedSection {
                        ForEach(state.installed) { ModelRow(model: $0) }
                        ForEach(incomplete) { IncompleteRow(model: $0) }
                    } header: {
                        SectionTitle(text: String(localized: "Models on This Mac"))
                    }
                }
            }
            if !first {
                LaunchOptions(advanced: advanced, expanded: advanced ? Set(LaunchOption.Section.allCases) : [])
            }
            Suggestions(variants: available, best: suggestions.first, first: first)
            if !state.catalog.suggestsForThisMac, let minimum = state.catalog.minimumMemory {
                Text("The models Splash suggests need at least \(minimum) GB of memory, and this Mac has \(Catalog.memory) GB. A smaller model may still run here: download one by its Hugging Face ID, or add model files from this Mac.")
                    .font(.appSubheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Grouped.inset)
            }
        }
        .transition(Motion.comingAndGoing)
        .animation(Motion.settle, value: Layout(installed: (state.installed + incomplete).map(\.id), downloading: state.installer.running,
                                                warming: warming, failure: state.installer.failure?.message,
                                                finished: state.installer.finished != nil,
                                                keyProblem: state.keyProblem, finding: state.findingCachedModels,
                                                shellCutShort: state.shellCutShort, plainCacheDeleted: state.server.plainCacheDeleted ?? 0,
                                                options: state.options, family: state.family(of: state.selection)))
        .animation(Motion.settle, value: state.server.stage)
    }

    /// Not the model picked, so that picking one of the same family is immediate.
    private struct Layout: Equatable {
        var installed: [String]
        var downloading: Bool
        var warming: Bool
        var failure: String?
        var finished: Bool
        var keyProblem: String?
        var finding: Bool
        var shellCutShort: Bool
        var plainCacheDeleted: Int64
        var options: ServeSettings
        var family: ModelFamily
    }

    /// While the first run looks for the models other tools left on this Mac, before it lists what
    /// to download.
    private var findingModels: some View {
        HStack(spacing: zoomed(6)) {
            ProgressView().controlSize(.small)
            Text("Looking for models already on this Mac…")
        }
        .font(.appBody)
        .foregroundStyle(.secondary)
        .textCase(nil)
        .padding(.top, zoomed(12))
        .padding(.bottom, zoomed(16))
    }
}

/// Over the page, the model running, or the one picked: the mark showing what the server does,
/// its name and state, what it is or what it is doing, and what to do next: start it or try
/// again, cancel, stop, switch to the one picked, restart with changed options, open a coding
/// agent, or chat. Under them, how far its download or its start's warm-up is.
private struct ServerHero: View {
    @Environment(AppState.self) private var state
    /// Whether the question to delete the model asks.
    @State private var deleting = false

    /// The model the card names.
    static func model(of state: AppState) -> String? {
        state.server.running ? state.server.model : state.selection
    }

    var body: some View {
        let server = state.server
        let model = Self.model(of: state)
        let installed = state.installed.first { $0.id == model }
        VStack(alignment: .leading, spacing: zoomed(16)) {
            Group {
                // A server's buttons have their own line, under the name, from its start to its
                // stop, whichever show: Switch to another model picked left the name no room
                // beside them, and a card that grew only then moved the page at each pick.
                if server.running {
                    stacked(model, installed)
                } else {
                    // One line, unless it would cut the name short.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 0) {
                            HStack(spacing: zoomed(18)) { identity(model, installed) }
                            Spacer(minLength: zoomed(16))
                            HStack(spacing: zoomed(10)) {
                                actions.fixedSize()
                                menu(installed)
                            }
                        }
                        stacked(model, installed)
                    }
                }
            }
            // As tall as the two lines, whichever layout shows, so that a start, a stop or a
            // switch moves nothing under the card: 68 points of mark, 16 between and 44 of button.
            .frame(minHeight: zoomed(128))
            .lineLimit(1)
            .controlSize(.large)
            if server.phase == .starting && server.step == .warming { WarmupRow() }
            if state.installer.running && state.installer.model == model { DownloadRow() }
        }
        .padding(zoomed(26))
        .background {
            RoundedRectangle(cornerRadius: zoomed(20)).fill(.quaternary.opacity(0.35))
            RoundedRectangle(cornerRadius: zoomed(20))
                .fill(LinearGradient(colors: [Color.splash.opacity(0.12), .clear], startPoint: .topLeading, endPoint: .center))
        }
        .overlay { RoundedRectangle(cornerRadius: zoomed(20)).strokeBorder(Color.splash.opacity(0.25)) }
        // Its words and buttons change at once, as a control's title does: cross-faded as the
        // server's stage changed the window (`MainView`), the old ones drew over the new.
        .transaction { $0.animation = nil }
    }

    /// The mark, the model's name and state, and the line under them.
    @ViewBuilder private func identity(_ model: String?, _ installed: InstalledModel?) -> some View {
        MarkBadge(size: zoomed(68))
        VStack(alignment: .leading, spacing: zoomed(6)) {
            HStack(spacing: zoomed(12)) {
                // At its end, as the Server button cuts the model's name.
                Text(model.map(state.displayName(of:)) ?? "")
                    .font(.appTitle.weight(.bold))
                    .truncationMode(.tail)
                pill.fixedSize()
            }
            detail(installed)
                .font(.appCallout)
                .foregroundStyle(.secondary)
        }
    }

    /// The name and its menu, the buttons on a line under them, at the name's edge.
    private func stacked(_ model: String?, _ installed: InstalledModel?) -> some View {
        VStack(alignment: .leading, spacing: zoomed(16)) {
            HStack(spacing: zoomed(18)) {
                identity(model, installed)
                Spacer(minLength: 0)
                menu(installed)
            }
            HStack(spacing: zoomed(10)) { actions.fixedSize() }
                .padding(.leading, zoomed(68) + zoomed(18))
        }
    }

    @ViewBuilder private func menu(_ installed: InstalledModel?) -> some View {
        if let installed {
            Menu {
                ModelActions(model: installed, deleting: $deleting)
            } label: {
                Image(systemName: "ellipsis").frame(width: zoomed(36), height: zoomed(36)).contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.hover)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Model Actions")
            .accessibilityLabel("Model Actions")
            .modifier(DeletionQuestion(model: installed, deleting: $deleting))
        }
    }

    /// Whether the model picked is the one that failed, so that Start tries it again.
    private var failedPicked: Bool {
        if case .failed = state.server.phase { state.server.model == state.selection } else { false }
    }

    /// Whether the server's failure is of another model than the one the card names, which then
    /// shows as not running.
    private var othersFailure: Bool {
        if case .failed = state.server.phase { !failedPicked } else { false }
    }

    /// The server's state in a word or two, beside the name.
    private var pill: some View {
        let on = !othersFailure && state.serverStatus.look != .off && state.serverStatus.look != .failed
        return HStack(spacing: zoomed(5)) {
            Light(color: on ? .splash : state.serverStatus.look == .failed && !othersFailure ? .red : .secondary.opacity(0.5))
            Text(othersFailure ? String(localized: "Not running") : state.serverStatus.phrase)
        }
        .font(.appCaption.weight(.medium))
        .foregroundStyle(on ? AnyShapeStyle(Color.splash) : AnyShapeStyle(.secondary))
        .padding(.horizontal, zoomed(11))
        .padding(.vertical, zoomed(4))
        .background(on ? AnyShapeStyle(Color.splash.opacity(0.12)) : AnyShapeStyle(.quaternary.opacity(0.6)), in: .capsule)
    }

    /// While it starts, the step; while it serves, where; else what the model is and its size.
    @ViewBuilder private func detail(_ installed: InstalledModel?) -> some View {
        let server = state.server
        switch server.phase {
        case .starting:
            // The step, with its seconds once it takes long enough to wonder about.
            let step = server.step.title
            TimelineView(.periodic(from: server.stepSince, by: 1)) { context in
                let seconds = Int(context.date.timeIntervalSince(server.stepSince))
                Text(seconds < 3 ? "\(step)…" : "\(step) · \(seconds)s").monospacedDigit()
            }
            .help(server.step.note ?? "")
        case .ready where !server.recovering:
            HStack(spacing: zoomed(4)) {
                Text(server.asleep ? "\(server.serving.title) · " + String(localized: "Port \(String(server.settings.port))")
                        : String(localized: "Port \(String(server.settings.port))"))
                    .fixedSize()
                    .help(server.asleep ? "It freed its memory while idle and loads again with the next message." : "")
                CopyButton(copy: state.copyAPIAddress)
                    .buttonStyle(.hover)
                    .help("Copy API Address: \(state.apiAddress)")
                    .accessibilityLabel("Copy API Address")
                AgentsPopup()
                    .foregroundStyle(.primary)
            }
        default:
            let about = installed.map { installed in
                ([state.catalog.about(of: installed.id).map(Catalog.localized),
                  installed.missing ? String(localized: "Not found") : installed.bytes.map(Format.size)]
                 + state.fileWords(of: installed.id))
                    .compactMap { $0 }.joined(separator: " · ")
            } ?? ""
            Text(about.isEmpty ? installed?.id ?? "" : about)
                .truncationMode(.middle)
                .help(installed?.id ?? "")
        }
    }

    @ViewBuilder private var actions: some View {
        let server = state.server
        switch server.phase {
        case .stopped, .failed:
            Button { if let model = state.selection { state.start(model) } } label: {
                Text(failedPicked ? "Try Again" : "Start").frame(minWidth: zoomed(44), maxWidth: zoomed(180))
            }
            .buttonStyle(.primary)
            .disabled(!(state.selection.map(state.canStart) ?? false))
        case .starting:
            LateButton(title: String(localized: "Cancel")) { state.stop() }
        case .stopping:
            if server.next != nil { LateButton(title: String(localized: "Cancel")) { state.stop() } }
        case .ready:
            if let selection = state.selection, selection != server.model {
                Button("Stop") { state.stop() }
                    .buttonStyle(.soft)
                Button { state.start(selection) } label: {
                    Text("Switch to \(state.displayName(of: selection))").frame(maxWidth: zoomed(180))
                }
                    .buttonStyle(.primary)
                    .disabled(!state.canStart(selection))
            } else {
                Button("Stop") { state.stop() }
                    .buttonStyle(.soft)
                if state.optionsChanged, let model = server.model {
                    Button("Restart to Apply") { state.start(model) }
                        .buttonStyle(.primary)
                        .disabled(!state.canStart(model))
                } else {
                    Button("Open Chat") { state.section = .chat }.buttonStyle(.primary)
                }
            }
        }
    }
}

/// A button that takes clicks half a second after it shows: one that takes the place of the button
/// just clicked would take the second click of a double click.
private struct LateButton: View {
    let title: String
    let action: () -> Void
    @State private var armed = false

    var body: some View {
        Button(title) { if armed { action() } }
            .buttonStyle(.soft)
            .task {
                try? await Task.sleep(for: .milliseconds(500))
                armed = true
            }
    }
}

/// What the model that runs has done: its figures and its requests. It reads them itself, so that a
/// poll or a request finishing redraws this section alone, not the whole screen.
private struct ActivitySection: View {
    @Environment(AppState.self) private var state
    let advanced: Bool

    var body: some View {
        GroupedSection {
            ActivityFigures(activity: state.server.activity, context: state.server.context)
            RequestLog(requests: state.server.requests, totals: RequestLog.totals(state.server.activity, requests: state.server.requests),
                       open: advanced)
        } header: {
            SectionTitle(text: String(localized: "Activity"))
        }
    }
}

/// How the model that runs does since it started: how fast it answers and reads prompts on average,
/// how soon an answer starts; the context limit it serves, and the memory it holds now.
private struct ActivityFigures: View {
    let activity: Server.Activity
    let context: Int?

    var body: some View {
        let latency = activity.firstToken.map(Format.latency)
        let memory = activity.memory.map { Format.parts(Format.memory($0)) }
        HStack(spacing: 0) {
            Figure(value: activity.generation.map(Format.whole), unit: String(localized: "tok/s"), caption: String(localized: "Answering"),
                   help: String(localized: "Average since the model started"))
            Figure(value: activity.reading.map(Format.whole), unit: String(localized: "tok/s"), caption: String(localized: "Reading prompts"),
                   help: String(localized: "Average since the model started"))
            Figure(value: latency?.0, unit: latency?.1, caption: String(localized: "To first token"), help: String(localized: "Median since the model started"))
            Figure(value: context.map(ContextLength.figure), caption: String(localized: "Context limit"), help: String(localized: "The tokens a conversation can hold"))
            Figure(value: memory?.0, unit: memory?.1, caption: String(localized: "Memory"), help: String(localized: "What the engine holds in memory now"))
        }
        .padding(.vertical, zoomed(6))
        .animation(Motion.settle, value: activity)
    }
}

/// The requests since the model started, their totals on the row, and when opened, a line for
/// each in a box of its own that scrolls, from the top down, following the latest once full.
struct RequestLog: View {
    let requests: [ServedRequest]
    let totals: String?
    @State var open = false

    var body: some View {
        DisclosureRow(title: String(localized: "Requests"), open: $open, detail: totals)
        if open {
            Fold {
                // Eight whole rows, clear of the box's edges, so that followed at the latest the
                // first line shows whole.
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if requests.isEmpty {
                            Text("No requests yet.").font(.appCallout).foregroundStyle(.tertiary).frame(height: zoomed(22))
                        }
                        ForEach(requests) { request in
                            RequestRow(request: request)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, zoomed(10))
                }
                .frame(height: zoomed(22) * 8)
                .defaultScrollAnchor(.top, for: .alignment)
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .padding(.vertical, zoomed(8))
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: zoomed(8)))
            }
        }
    }

    /// Nil before the first request. The rows are no count of the answered: they keep the latest 1,000 (`ServedRequest.kept`).
    static func totals(_ activity: Server.Activity, requests: [ServedRequest]) -> String? {
        guard activity.served > 0 || !requests.isEmpty else { return nil }
        let running = requests.count(where: \.running)
        var parts = [activity.served.formatted(), String(localized: "\(Format.count(activity.generated)) tokens out"),
                     String(localized: "\(Format.count(activity.read)) in")]
        if activity.cached > 0 { parts.append(String(localized: "\(Format.count(activity.cached)) cached")) }
        if running > 0 { parts.append(String(localized: "\(running) running")) }
        return parts.joined(separator: " · ")
    }
}

/// How far a request has got or why it waits; once it ended, its tokens and speed, or why it failed or runs again.
private struct RequestRow: View {
    let request: ServedRequest

    var body: some View {
        HStack(spacing: zoomed(8)) {
            Text(request.time).font(.appSubheadline).foregroundStyle(.tertiary).frame(width: zoomed(56), alignment: .leading)
            if let end = request.end {
                switch end.outcome {
                case .cancelled:
                    Text("Cancelled").foregroundStyle(.secondary)
                case .retried:
                    Text("Run again after the engine restart").foregroundStyle(.secondary)
                case .error:
                    Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor).font(.system(size: zoomed(11)))
                    Text(end.message ?? "").foregroundStyle(.secondary)
                case .done, .started:
                    Text(tokens(end.output ?? 0)).modifier(TokensColumn())
                    Text(Self.facts(end)).foregroundStyle(.secondary)
                }
            } else if request.gone {
                Text("Ended").foregroundStyle(.secondary)
            } else {
                let input = request.input ?? 0
                let spinner = ProgressView().controlSize(.mini)
                switch request.stage {
                case .waiting(let why):
                    spinner
                    Text(why)
                    Text("\(input.formatted()) in").foregroundStyle(.secondary)
                case .reading(let read):
                    spinner
                    Text("Reading \(Int(Double(read) / Double(max(input, 1)) * 100))%")
                    Text("\(read.formatted()) of \(input.formatted()) in").foregroundStyle(.secondary)
                case .answering(let written):
                    HStack(spacing: zoomed(8)) {
                        spinner
                        Text(tokens(written))
                    }
                    .modifier(TokensColumn())
                    Text("Answering · \(input.formatted()) in").foregroundStyle(.secondary)
                }
            }
        }
        .font(.appCallout)
        .monospacedDigit()
        .lineLimit(1)
        .frame(height: zoomed(22))
        .help(request.end?.raw ?? "")
        .contextMenu {
            if let line = request.end?.raw {
                Button("Copy Line") { NSPasteboard.put(line) }
            }
        }
    }

    private static func facts(_ end: RequestEntry) -> String {
        [end.rate.map { String(localized: "\($0.formatted(.number.precision(.fractionLength(1)))) tok/s") },
         end.firstToken.map { String(localized: "first \(Format.seconds($0))") },
         end.input.map { String(localized: "\($0.formatted()) in") },
         end.cached.flatMap { $0 > 0 ? String(localized: "\($0.formatted()) cached") : nil }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// The column of the tokens a request wrote, or has so far: their units under one another, so that
/// what follows lines up from row to row and stays where it is as the request ends.
private struct TokensColumn: ViewModifier {
    func body(content: Content) -> some View {
        content.frame(minWidth: zoomed(104), alignment: .trailing)
    }
}

/// So many tokens, as a request's line says them.
private func tokens(_ count: Int) -> String {
    count == 1 ? String(localized: "1 token") : String(localized: "\(count.formatted()) tokens")
}

/// The coding agents to open on the model that runs, in the drawer's terminals, in the folder they
/// work in, which it names; that folder to choose; and the model's API address to copy.
private struct AgentsPopup: View {
    @Environment(AppState.self) private var state
    private static let folder = "folder", copy = "copy"

    var body: some View {
        let folder = state.agentFolder?.lastPathComponent
        PopupMenu(header: folder.map { String(localized: "Open in \($0)") } ?? String(localized: "Open in a Terminal"),
                  items: Agent.allCases.map { PopupItem(id: $0.rawValue, title: folder == nil ? "\($0.title)…" : $0.title) }
                      + [PopupItem(id: Self.folder, title: String(localized: "Choose Folder…"), separated: true),
                         PopupItem(id: Self.copy, title: String(localized: "Copy API Address"), separated: true)],
                  chosen: nil, above: true) { choice in
            if let agent = Agent(rawValue: choice) {
                state.open(agent)
            } else if choice == Self.folder {
                state.chooseAgentFolder()
            } else {
                state.copyAPIAddress()
            }
        } label: {
            HStack(spacing: zoomed(4)) {
                Text("Coding Agents")
                MenuChevron()
            }
            .padding(.horizontal, zoomed(10))
            .padding(.vertical, zoomed(5))
        }
        .fixedSize()
        .help("Open a coding agent in a terminal of the drawer, connected to this model")
    }
}

/// A section's title, the same in every state of the screen.
struct SectionTitle: View {
    let text: String

    var body: some View {
        Text(text).font(.appHeadline).foregroundStyle(.primary).textCase(nil)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Something that ended: why it failed, or how it went, with any log and a way out.
private struct NoticeRow: View {
    @Environment(AppState.self) private var state
    /// In place of the warning sign, the quieter symbol of something that only says how it went.
    var quietSymbol: String?
    let title: String
    let message: String
    /// The log that says more, which Show Log opens in the window's drawer.
    var log: LogSource?
    var dismiss: (() -> Void)?
    /// The way out, with its button's title.
    var action: (title: String, run: () -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: zoomed(10)) {
            if let quietSymbol {
                Image(systemName: quietSymbol).foregroundStyle(.secondary)
            } else {
                Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
            }
            VStack(alignment: .leading, spacing: zoomed(4)) {
                Text(title).font(.appHeadline)
                Text(message)
                    .font(.appCallout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(4)
                    .help(message)
            }
            Spacer(minLength: zoomed(12))
            if let log {
                Button("Show Log") { state.showLog(log) }
            }
            if let action { Button(action.title, action: action.run) }
            if let dismiss {
                Button(action: dismiss) { Image(systemName: "xmark") }
                    .buttonStyle(.hover)
                    .foregroundStyle(.secondary)
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss")
            }
        }
        .padding(.vertical, zoomed(4))
    }
}

private struct DownloadRow: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let installer = state.installer
        VStack(alignment: .leading, spacing: zoomed(8)) {
            HStack {
                let name = installer.model.map(state.displayName(of:)) ?? ""
                // A check says so until it finds something to download.
                Text(installer.work.phrase(name, downloading: installer.progress != nil))
                    .font(.appHeadline)
                Spacer()
                // A deletion is quick, and cut short it would leave files no one uses.
                if installer.work != .removal { Button("Cancel") { installer.cancel() } }
            }
            if let progress = installer.progress {
                ProgressView(value: progress.fraction)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(caption).font(.appCallout).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(.vertical, zoomed(4))
    }

    private var caption: String {
        let installer = state.installer
        guard let progress = installer.progress else {
            if let draft = installer.draftProgress {
                return String(localized: "Downloading its draft: \(Format.size(draft.done)) of \(Format.size(draft.total))")
            }
            switch installer.work {
            case .download, .component: return String(localized: "Preparing download…")
            case .check: return String(localized: "Asking Hugging Face…")
            case .removal: return String(localized: "Removing its files…")
            }
        }
        let amount = String(localized: "\(Format.size(progress.done)) of \(Format.size(progress.total))")
        guard let remaining = installer.remaining else { return amount }
        if remaining < .seconds(60) { return String(localized: "\(amount) — less than a minute left") }
        let time = remaining.formatted(.units(allowed: [.hours, .minutes], width: .wide, maximumUnitCount: 1))
        return String(localized: "\(amount) — about \(time) left")
    }
}

/// A start's warm-up: how far it is, as the engine counts its steps (`Server.warmup`), and why it
/// can take long. A step is one of the commands it runs, so the bar moves by them, not by time.
private struct WarmupRow: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let server = state.server
        VStack(alignment: .leading, spacing: zoomed(8)) {
            HStack {
                Text("Warming up \(server.model.map(state.displayName(of:)) ?? "")").font(.appCallout.weight(.semibold))
                Spacer()
                if let warmup = server.warmup {
                    Text("\(warmup.steps_done) of \(warmup.steps) steps").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if let warmup = server.warmup {
                ProgressView(value: Double(warmup.steps_done), total: Double(warmup.steps))
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            Text(server.step.note ?? "").font(.appCallout).foregroundStyle(.secondary)
        }
        .padding(.vertical, zoomed(4))
    }
}

/// A model to pick for Start, with its Hugging Face ID, which tells its variants apart.
private struct ModelRow: View {
    @Environment(AppState.self) private var state
    let model: InstalledModel
    @State private var hovering = false
    /// Whether the question to delete the model asks.
    @State private var deleting = false

    var body: some View {
        let selected = state.selection == model.id
        let detail = ([model.id, model.missing ? String(localized: "Not found") : model.bytes.map(Format.size)]
                      + state.fileWords(of: model.id))
            .compactMap { $0 }.joined(separator: " · ")
        Button { state.selection = model.id } label: {
            HStack(spacing: zoomed(8)) {
                VStack(alignment: .leading, spacing: zoomed(2)) {
                    Text(state.catalog.name(of: model.id))
                    Text(detail)
                        .font(.appCallout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Text(phase ?? "").foregroundStyle(.secondary)
                // Room for the menu's button, which shows under the pointer, so that nothing moves.
                Color.clear.frame(width: zoomed(24), height: zoomed(24))
                // One check at a time: it shows within `quick` and leaves at once.
                Image(systemName: "checkmark")
                    .font(.system(size: zoomed(13), weight: .semibold))
                    .foregroundStyle(.tint)
                    .frame(width: zoomed(16))
                    .opacity(selected ? 1 : 0)
                    .animation(selected ? Motion.quick : nil, value: selected)
            }
            // Its words change in place and the row moves as one: animated apart, a phrase would slide over the check.
            .transaction { $0.animation = nil }
            .geometryGroup()
        }
        // The highlight kept while the pointer is on the menu's button.
        .buttonStyle(.hoverRow(hovered: hovering))
        .overlay(alignment: .trailing) {
            // Before the check.
            if hovering { RowMenuButton(trailing: zoomed(8) + zoomed(16) + zoomed(8)) { ModelActions(model: model, deleting: $deleting) } }
        }
        .onHover { hovering = $0 }
        .hoverRowAligned()
        .accessibilityLabel("\(state.displayName(of: model.id)), \(detail)")
        .accessibilityValue(phase ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(state.catalog.about(of: model.id).map(Catalog.localized) ?? model.id)
        .contextMenu { ModelActions(model: model, deleting: $deleting) }
        .modifier(DeletionQuestion(model: model, deleting: $deleting))
    }

    /// What the server does with this model, if anything.
    private var phase: String? {
        let server = state.server
        if server.next == model.id && server.model != model.id { return String(localized: "Up next") }
        guard server.running, server.model == model.id, server.phase != .stopped else { return nil }
        // Switched away from, it says Stopping…: the next model's own row says Up next.
        if server.phase == .stopping, server.next != model.id { return String(localized: "Stopping…") }
        return state.serverStatus.phrase
    }
}

/// Asks before a model's files are deleted.
private struct DeletionQuestion: ViewModifier {
    @Environment(AppState.self) private var state
    let model: InstalledModel
    @Binding var deleting: Bool

    func body(content: Content) -> some View {
        content
        // The question goes where its answer no longer could, as a start begun from the menu bar.
        .onChange(of: state.canDelete(model.id)) { _, can in if !can { deleting = false } }
        .confirmationDialog("Delete \(state.displayName(of: model.id))?", isPresented: $deleting) {
            Button("Delete", role: .destructive) { state.delete(model.id) }
        } message: {
            Text(model.missingFrom != nil
                 ? String(localized: "This removes what is left of the model’s files from the Hugging Face cache used by the splash command and other apps. Splash keeps files shared with other models and any drafts or LoRA adapters downloaded separately.")
                 : model.bytes.map { String(localized: "This removes the model’s files (\(Format.size($0))) from the Hugging Face cache used by the splash command and other apps. Splash keeps files shared with other models and any drafts or LoRA adapters downloaded separately.") }
                 ?? String(localized: "This removes the model’s files from the Hugging Face cache used by the splash command and other apps. Splash keeps files shared with other models and any drafts or LoRA adapters downloaded separately."))
        }
    }
}

/// What can be done with a model, as the card's menu, its row's button and a right click on its
/// row give it: choose its draft, LoRA adapter and chat template, and a GGUF's vision projector for
/// model files on this Mac; then show such files in the Finder or take them off the list, or, for a
/// model Splash installed, check it for updates, which its starts don't ask the Hub for, copy its ID
/// or delete it.
private struct ModelActions: View {
    @Environment(AppState.self) private var state
    let model: InstalledModel
    @Binding var deleting: Bool

    var body: some View {
        if model.gguf && model.local {
            fileChoice(String(localized: "Vision Projector"), \.projector, reset: String(localized: "Remove Vision Projector"),
                       message: String(localized: "Choose the GGUF vision projector for this model, such as mmproj-BF16.gguf."))
        }
        componentMenu(.draft)
        componentMenu(.lora)
        fileChoice(String(localized: "Chat Template"), \.chatTemplate, reset: String(localized: "Use Default Chat Template"),
                   message: String(localized: "Choose a Jinja template for this model. It takes effect the next time the model starts."))
        Divider()
        if model.local {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: model.id)]) }
            Button("Remove from List") { state.removeLocal(model.id) }
        } else {
            let busy = !state.ready || state.installer.running || state.serving(model.id)
            Button("Check for Updates") { state.checkForUpdates(model.id) }
                .disabled(busy)
            CopyModelID(id: model.id)
            Divider()
            Button("Delete…", role: .destructive) { deleting = true }
                .disabled(!state.canDelete(model.id))
        }
    }

    /// Keep the current folder in the menu even when it came from this Mac, outside the Hub cache.
    private func componentMenu(_ kind: ModelComponent) -> some View {
        let selection = Binding(get: { state.componentPath(kind, for: model.id) },
                                set: { state.setComponent(kind, path: $0, for: model.id) })
        let changing = state.installer.running && state.installer.work == .component(kind, model: model.id)
        // A nested inline Picker in this context menu produces disabled items on macOS.
        func option(_ label: String, _ path: String?) -> some View {
            Button { selection.wrappedValue = path } label: {
                if selection.wrappedValue == path {
                    Label(label, systemImage: "checkmark")
                } else {
                    Text(verbatim: label)
                }
            }
        }
        return Menu(kind.title) {
            let installed = state.components(kind)
            option(kind == .draft ? String(localized: "Automatic") : String(localized: "None"), nil)
            if let current = selection.wrappedValue, !installed.contains(where: { $0.path == current }) {
                option(URL(filePath: current).lastPathComponent, current).help(current)
            }
            ForEach(installed, id: \.path) { item in
                option(item.repo, item.path).help(item.path)
            }
            Divider()
            Button("Choose Local Folder…") {
                let message = kind == .draft ? String(localized: "Choose the folder of a DFlash2 draft for this model.")
                    : String(localized: "Choose a PEFT folder containing adapter_config.json and adapter_model.safetensors.")
                choose(selection, directory: true, message: message)
            }
            Button("Download from Hugging Face…") { state.downloadSheet = .component(kind, model: model.id) }
                .disabled(state.installer.running || !state.ready)
        }
        .disabled(changing || state.removing(model.id))
    }

    /// A projector or template only needs a submenu once there is a file to change or clear.
    @ViewBuilder private func fileChoice(_ title: String, _ key: WritableKeyPath<AppState.ModelFiles, String?>,
                                         reset: String, message: String) -> some View {
        let file = Binding(get: { state.modelFiles[model.id]?[keyPath: key] },
                           set: { state.modelFiles[model.id, default: AppState.ModelFiles()][keyPath: key] = $0 })
        if let path = file.wrappedValue {
            Menu(title) {
                Text(URL(filePath: path).lastPathComponent).help(path)
                Button("Change…") { choose(file, projector: key == \.projector, message: message) }
                Button(reset) { file.wrappedValue = nil }
            }
        } else {
            Button("Choose \(title)…") { choose(file, projector: key == \.projector, message: message) }
        }
    }

    private func choose(_ file: Binding<String?>, directory: Bool = false, projector: Bool = false, message: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !directory
        panel.canChooseDirectories = directory
        if projector {
            panel.allowedContentTypes = UTType(filenameExtension: "gguf").map { [$0] } ?? []
        }
        if let path = file.wrappedValue {
            panel.directoryURL = URL(filePath: path).deletingLastPathComponent()
        } else if model.local {
            let url = URL(filePath: model.id)
            panel.directoryURL = model.id.hasSuffix(".gguf") ? url.deletingLastPathComponent() : url
        }
        panel.prompt = String(localized: "Choose")
        panel.message = message
        guard panel.runModal() == .OK, let url = panel.url else { return }
        file.wrappedValue = url.path
    }
}

/// The suggested models this Mac can run and has not, a card each, two to a line.
struct Suggestions: View {
    @Environment(AppState.self) private var state
    @Environment(\.pageEnd) private var pageEnd
    let variants: [Catalog.Variant]
    /// The one recommended.
    let best: Catalog.Variant?
    /// Whether no model is on this Mac yet.
    let first: Bool

    var body: some View {
        if !variants.isEmpty {
            VStack(alignment: .leading, spacing: Grouped.inset) {
                SectionTitle(text: String(localized: "Available to Download"))
                    .padding(.horizontal, Grouped.inset)
                Pairs(spacing: zoomed(16)) {
                    ForEach(variants, id: \.id) { variant in
                        SuggestedCard(variant: variant, recommended: variant == best,
                                      lead: first && !state.installer.running && !state.findingCachedModels && variant == best)
                            .transition(Motion.comingAndGoing)
                    }
                }
                // Cards take their new places at once, as one goes to download: sliding there, they
                // crossed over each other. The grid still moves with the page.
                .animation(nil, value: variants.map(\.id))
                .geometryGroup()
            }
            .background(alignment: .bottom) { ViewAnchor { pageEnd?.view = $0 }.frame(height: 1) }
        }
    }
}

/// A model installed here whose files are gone, to download again.
struct IncompleteRow: View {
    @Environment(AppState.self) private var state
    let model: InstalledModel
    @State private var deleting = false

    func words(_ catalog: Catalog) -> (title: String, message: String) {
        let folder = ((model.missingFrom ?? "") as NSString).abbreviatingWithTildeInPath
        return (String(localized: "\(catalog.name(of: model.id)) · Files missing"),
                String(localized: "\(model.id): files are gone from \(folder). Download it again, or connect the disk it was on."))
    }

    var body: some View {
        let words = words(state.catalog)
        HStack(alignment: .firstTextBaseline, spacing: zoomed(8)) {
            NoticeRow(title: words.title, message: words.message,
                      action: state.ready && !state.installer.running ? (String(localized: "Download Again"), { state.download(model.id) }) : nil)
            RowMenuButton(trailing: 0) { actions }
        }
        .contextMenu { actions }
        .modifier(DeletionQuestion(model: model, deleting: $deleting))
    }

    @ViewBuilder private var actions: some View {
        CopyModelID(id: model.id)
        Divider()
        Button("Delete…", role: .destructive) { deleting = true }
            .disabled(!state.canDelete(model.id))
    }
}

/// Views two to a line, in columns of one width, each as tall as the taller of its pair. All of
/// them are laid out: a lazy grid lets go of those a change will leave out of sight as the change
/// begins, as the options opening above the suggestions did, and they vanished from the page while
/// it was still moving.
private struct Pairs: Layout {
    /// Between two views side by side, and between two lines.
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let heights = heights(of: subviews, column: column(in: width))
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(heights.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let column = column(in: bounds.width)
        var y = bounds.minY
        for (line, height) in heights(of: subviews, column: column).enumerated() {
            for (side, view) in subviews.dropFirst(line * 2).prefix(2).enumerated() {
                view.place(at: CGPoint(x: bounds.minX + CGFloat(side) * (column + spacing), y: y),
                           proposal: ProposedViewSize(width: column, height: height))
            }
            y += height + spacing
        }
    }

    private func column(in width: CGFloat) -> CGFloat {
        max((width - spacing) / 2, 0)
    }

    private func heights(of subviews: Subviews, column: CGFloat) -> [CGFloat] {
        stride(from: 0, to: subviews.count, by: 2).map { first in
            subviews.dropFirst(first).prefix(2).map { $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height }.max() ?? 0
        }
    }
}

private struct SuggestedCard: View {
    @Environment(AppState.self) private var state
    let variant: Catalog.Variant
    let recommended: Bool
    let lead: Bool

    var body: some View {
        HStack(spacing: zoomed(10)) {
            VStack(alignment: .leading, spacing: zoomed(5)) {
                Text(variant.name).fontWeight(.semibold)
                Text(([recommended ? String(localized: "Recommended") : nil, Catalog.localized(variant.about), Format.size(Format.gigabytes(variant.size))]
                    as [String?]).compactMap { $0 }.joined(separator: " · "))
                    .font(.appCallout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Download") { state.download(variant.id) }
                .disabled(state.installer.running || !state.ready)
                .help(state.downloadStatus.map { "One at a time: \($0)" } ?? "")
                .prominent(lead)
        }
        .padding(.horizontal, zoomed(18))
        .padding(.vertical, zoomed(15))
        .frame(minHeight: zoomed(80), maxHeight: .infinity)
        .background(Color(nsColor: .quaternarySystemFill), in: .rect(cornerRadius: Grouped.corner))
        .help(variant.id)
        .contextMenu { CopyModelID(id: variant.id) }
        .geometryGroup()
    }
}

/// What a check for updates or a deletion did, as the installer reported it.
private struct FinishedRow: View {
    @Environment(AppState.self) private var state
    let model: String
    let result: Installer.Result

    var body: some View {
        let words = Installer.words(result, name: state.displayName(of: model))
        NoticeRow(quietSymbol: words.done ? "checkmark.circle.fill" : "exclamationmark.circle.fill", title: words.title,
                  message: words.detail, log: words.done ? nil : .downloads, dismiss: state.installer.dismiss)
    }
}

private struct CopyModelID: View {
    let id: String

    var body: some View {
        Button("Copy Model ID") { NSPasteboard.put(id) }
    }
}

/// What the download sheet asks for: a model, or a part of one, bound to the model whose menu
/// asked, whichever model is picked.
enum DownloadTarget: Hashable, Identifiable {
    case model
    case component(ModelComponent, model: String)

    var id: Self { self }
}

/// A model may specify a variant after the colon, a LoRA a folder within its repository.
private func repository(_ input: String, acceptingSuffix: (Substring) -> Bool) -> String? {
    let text = String(input.trimmingCharacters(in: .whitespaces).trimmingPrefix("https://huggingface.co/"))
    let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    guard let id = parts.first,
          id.wholeMatch(of: /[A-Za-z0-9_](?:[A-Za-z0-9._-]*[A-Za-z0-9_])?\/[A-Za-z0-9_](?:[A-Za-z0-9._-]{0,94}[A-Za-z0-9_])?/) != nil,
          !id.contains(".."), !id.contains("--"), !id.hasSuffix(".git") else { return nil }
    if let suffix = parts.dropFirst().first, !acceptingSuffix(suffix) { return nil }
    return text
}

extension ModelComponent {
    nonisolated func repositoryID(_ input: String) -> String? {
        repository(input) { folder in
            // Match the installer's relative path rules, including empty and whitespace-only parts.
            let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\\:*?[]"))
            return self == .lora && folder.rangeOfCharacter(from: forbidden) == nil &&
                folder.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
                    $0 != "." && $0 != ".." && !$0.allSatisfy(\.isWhitespace)
                }
        }
    }
}

private struct DownloadSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let target: DownloadTarget
    @State private var input = ""
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                TextField(target == .model ? String(localized: "Model") : String(localized: "Repository"), text: $input, prompt: Text(prompt))
                    .monospaced()
                    .focused($focused)
                    .onSubmit(download)
            } header: {
                switch target {
                case .model:
                    Text(state.catalog.suggestsForThisMac ? String(localized: "Download Another Model") : String(localized: "Download a Model"))
                        .font(.appHeadline)
                // A title each: Chinese sets a space before "LoRA" and none before its own words.
                case .component(.draft, _): Text("Download Draft Model").font(.appHeadline)
                case .component(.lora, _): Text("Download LoRA Adapter").font(.appHeadline)
                }
            } footer: {
                switch target {
                case .model:
                    Text("Any Hugging Face model Splash runs, such as unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M.")
                case .component(_, let model):
                    Text("Takes effect the next time \(state.displayName(of: model)) starts.")
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: zoomed(480))
        .onAppear { focused = true }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Download", action: download).disabled(id == nil)
            }
        }
    }

    private var prompt: String {
        switch target {
        case .model: String(localized: "owner/model or owner/model:variant")
        case .component(.draft, _): String(localized: "owner/name")
        case .component(.lora, _): String(localized: "owner/name or owner/name:de/peft")
        }
    }

    private var id: String? {
        guard state.ready, !state.installer.running else { return nil }
        switch target {
        case .model:
            return repository(input) { variant in
                !variant.contains("..") && variant.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]{0,63}/) != nil
            }
        case .component(let kind, let model):
            return state.isInstalled(model) ? kind.repositoryID(input) : nil
        }
    }

    private func download() {
        guard let id else { return }
        switch target {
        case .model: state.download(id)
        case .component(let kind, let model): state.downloadComponent(kind, repo: id, for: model)
        }
        dismiss()
    }
}

extension View {
    /// The screen's one prominent button.
    @ViewBuilder func prominent(_ on: Bool) -> some View {
        // No Return for it: a key pressed in a drawer's terminal or a field must not start a download.
        if on { buttonStyle(.primary) } else { buttonStyle(.soft) }
    }
}
