import SwiftUI

/// The menu bar item's panel.
struct MenuBarPanel: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @State private var models = false
    /// Measured, as a scroll view asks for no height of its own.
    @State private var modelRows: CGFloat = 0
    @State private var agents = false

    var body: some View {
        let server = state.server
        let model = server.phase == .stopped ? nil : server.model
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: zoomed(10)) {
                StatusMark(look: state.serverStatus.look, since: server.since)
                VStack(alignment: .leading, spacing: 1) {
                    // At its end, as the Server button cuts the model's name.
                    Text(model.map(state.displayName(of:)) ?? String(localized: "No model running"))
                        .font(.appHeadline)
                        .truncationMode(.tail)
                    if model != nil { Text(state.serverStatus.phrase).font(.appCallout).foregroundStyle(.secondary) }
                }
                .lineLimit(1)
            }
            .padding(.horizontal, zoomed(10))
            .padding(.vertical, zoomed(8))
            if let note = state.serverStatus.note {
                Text(note).font(.appCallout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, zoomed(10)).padding(.bottom, zoomed(6))
            }
            if server.phase == .ready {
                totals(server.activity)
            }
            if let download = state.downloadStatus {
                Text(download).font(.appCallout).foregroundStyle(.secondary).padding(.horizontal, zoomed(10)).padding(.bottom, zoomed(6))
            }
            Divider().padding(.horizontal, zoomed(8)).padding(.vertical, zoomed(4))
            PanelRow(title: String(localized: "Open Server")) { show(.server) }
            PanelRow(title: String(localized: "Open Chat")) { show(.chat) }
            Divider().padding(.horizontal, zoomed(8)).padding(.vertical, zoomed(4))
            if !state.installed.isEmpty {
                // Its rows, as Coding Agents' do, come and go at once, as a menu's items do: the
                // panel's window takes its new height at once. Faded and slid in, they drew over
                // the rows moving past them, a check under a chevron, the panel's content laid out
                // off its window's middle until the animation ended.
                PanelRow(title: String(localized: "Model"), open: models) { models.toggle() }
                if models {
                    let checked = state.checkedModel
                    ScrollView {
                        VStack(spacing: 1) {
                            ForEach(state.installed) { model in
                                PanelRow(title: state.displayName(of: model.id), indent: true, check: model.id == checked) {
                                    state.choose(model.id)
                                }
                                .disabled(!state.canStart(model.id))
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { modelRows = $0 }
                    }
                    .frame(height: min(modelRows, zoomed(400)))
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
            if let stop = state.stopItem {
                PanelRow(title: String(localized: "Stop \(state.displayName(of: stop.model))")) { state.stop() }
                    .disabled(!stop.enabled)
            }
            if server.phase == .ready {
                PanelRow(title: String(localized: "Coding Agents"), open: agents) { agents.toggle() }
                if agents {
                    ForEach(Agent.allCases) { agent in
                        PanelRow(title: state.agentFolder == nil ? "\(agent.title)…" : agent.title, indent: true) {
                            openWindow(id: "main")
                            state.open(agent)
                        }
                    }
                    PanelRow(title: String(localized: "Choose Folder…"), shortcut: state.agentFolder?.lastPathComponent, indent: true) {
                        state.chooseAgentFolder()
                    }
                    CopyButton(copy: state.copyAPIAddress) { PanelLabel(title: String(localized: "Copy API Address"), indent: true, check: $0) }
                        .buttonStyle(.hoverFlush)
                }
            }
            if server.running || !state.installed.isEmpty {
                Divider().padding(.horizontal, zoomed(8)).padding(.vertical, zoomed(4))
            }
            PanelRow(title: String(localized: "Quit Splash"), shortcut: "⌘Q") { NSApp.terminate(nil) }
        }
        .padding(zoomed(8))
        .font(.appBody)
        .frame(width: zoomed(340))
        .onAppear { state.panelShows = true }
        .onDisappear { state.panelShows = false }
    }

    private func totals(_ activity: Server.Activity) -> some View {
        let memory = activity.memory.map { Format.parts(Format.memory($0)) }
        return VStack(spacing: zoomed(10)) {
            HStack(spacing: 0) {
                Figure(value: activity.generation.map(Format.whole), unit: String(localized: "tok/s"), caption: String(localized: "Answering"), compact: true)
                Figure(value: activity.served.formatted(), caption: String(localized: "Requests"), compact: true)
                Figure(value: memory?.0, unit: memory?.1, caption: String(localized: "Memory"), compact: true)
            }
            HStack(spacing: 0) {
                Figure(value: Format.count(activity.generated), caption: String(localized: "Generated"), compact: true)
                Figure(value: Format.count(activity.read), caption: String(localized: "Prompt read"), compact: true)
                Figure(value: Format.count(activity.cached), caption: String(localized: "From cache"), compact: true)
            }
        }
        .padding(.horizontal, zoomed(10))
        .padding(.bottom, zoomed(8))
        .animation(Motion.settle, value: activity)
    }

    private func show(_ section: AppState.Section) {
        state.section = section
        openWindow(id: "main")
        NSApp.activate()
    }
}

private struct PanelRow: View {
    let title: String
    var shortcut: String?
    var open: Bool?
    var indent = false
    var check = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PanelLabel(title: title, shortcut: shortcut, open: open, indent: indent, check: check)
        }
        .buttonStyle(.hoverFlush)
        .accessibilityValue(open.map { $0 ? String(localized: "Expanded") : String(localized: "Collapsed") } ?? "")
        .accessibilityAddTraits(check ? .isSelected : [])
    }
}

private struct PanelLabel: View {
    let title: String
    var shortcut: String?
    var open: Bool?
    var indent = false
    var check = false

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            if let shortcut { Text(shortcut).foregroundStyle(.secondary) }
            if let open {
                Image(systemName: "chevron.right")
                    .font(.appCaption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .accessibilityHidden(true)
            }
            if check {
                Image(systemName: "checkmark").font(.system(size: zoomed(12), weight: .semibold)).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, indent ? zoomed(26) : zoomed(12))
        .padding(.trailing, zoomed(12))
        .padding(.vertical, zoomed(11))
    }
}
