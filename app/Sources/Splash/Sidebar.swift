import SwiftUI

/// Which chats the list shows, as the sidebar's Library picks them.
enum ChatFilter: CaseIterable {
    case all, pinned

    var title: String {
        switch self {
        case .all: String(localized: "All Chats")
        case .pinned: String(localized: "Pinned")
        }
    }

    var symbol: String {
        switch self {
        case .all: "bubble.left.and.bubble.right"
        case .pinned: "pin"
        }
    }

    func holds(_ conversation: Conversation) -> Bool {
        self == .all || conversation.pinned != nil
    }
}

/// The window's first column: New Chat; the chats the list beside it shows, all of them or those
/// pinned; the models on this Mac, each opening the Server with that model picked; and at its foot
/// the Server's state, which opens the Server.
struct NavigationSidebar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        // The list ends over the Server's card: scrolled under it, its rows read through the card.
        VStack(spacing: 0) {
            list
            ServerCard()
                .padding(zoomed(10))
                .animation(nil, value: state.server.stage)
        }
        .background(Color.sidebarSurface)
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: zoomed(4)) {
                NewChatButton()
                header(String(localized: "Library"))
                ForEach(ChatFilter.allCases, id: \.self) { filter in
                    let count = state.chats.conversations.count(where: filter.holds)
                    SidebarRow(title: filter.title, symbol: filter.symbol,
                               held: state.section == .chat && state.chatFilter == filter) {
                        state.chatFilter = filter
                        state.section = .chat
                    } trailing: {
                        Text("\(count)")
                            .font(.appSubheadline)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityValue(count == 1 ? "1 chat" : "\(count) chats")
                }
                if !state.installed.isEmpty {
                    header(String(localized: "Models"))
                    ForEach(state.installed) { model in
                        let serves = state.server.running && state.server.model == model.id
                        SidebarRow(title: state.displayName(of: model.id), symbol: "cube",
                                   held: state.section == .server && state.selection == model.id) {
                            state.selection = model.id
                            state.section = .server
                        } trailing: {
                            if serves { Light() }
                        }
                        .help(model.id)
                        .accessibilityValue(serves ? state.serverStatus.phrase : "")
                    }
                }
            }
            .padding(.horizontal, zoomed(12))
            .padding(.vertical, zoomed(10))
            // What it says changes at once, whatever the server's stage animates the window with
            // (`MainView`): a status or a light fading drew over what it replaced.
            .animation(nil, value: state.server.stage)
            .animation(nil, value: state.installed.map(\.id))
        }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.appCaption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, zoomed(10))
            .padding(.top, zoomed(16))
            .padding(.bottom, zoomed(4))
            .accessibilityAddTraits(.isHeader)
    }
}

/// A destination of the sidebar: its symbol in the mark's color, its title, and what it says at its
/// end, highlighted as the app's buttons are, held while it is what the window shows.
private struct SidebarRow<Trailing: View>: View {
    let title: String
    let symbol: String
    let held: Bool
    let action: () -> Void
    @ViewBuilder let trailing: Trailing

    var body: some View {
        Button(action: action) {
            HStack(spacing: zoomed(10)) {
                Image(systemName: symbol)
                    .font(.system(size: zoomed(17)))
                    .foregroundStyle(Color.splash)
                    .frame(width: zoomed(24))
                    .accessibilityHidden(true)
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }
            .contentShape(.rect)
        }
        .buttonStyle(HoverStyle(padding: EdgeInsets(top: zoomed(12), leading: zoomed(10), bottom: zoomed(12), trailing: zoomed(10)),
                                shape: AnyShape(.rect(cornerRadius: zoomed(12))), held: held))
        .accessibilityLabel(title)
        .accessibilityAddTraits(held ? .isSelected : [])
    }
}

/// A new chat, from wherever the window is.
private struct NewChatButton: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Button {
            state.section = .chat
            state.newChat()
            state.draft.focus()
        } label: {
            HStack(spacing: zoomed(10)) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: zoomed(17)))
                    .foregroundStyle(Color.splash)
                    .frame(width: zoomed(24))
                    .accessibilityHidden(true)
                Text("New Chat").fontWeight(.semibold)
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(HoverStyle(padding: EdgeInsets(top: zoomed(15), leading: zoomed(10), bottom: zoomed(15), trailing: zoomed(10)),
                                shape: AnyShape(.rect(cornerRadius: zoomed(12)))))
        .background(Color.contentSurface.opacity(0.7), in: .rect(cornerRadius: zoomed(12)))
        .overlay { RoundedRectangle(cornerRadius: zoomed(12)).strokeBorder(.separator) }
        .help("New Chat (⌘N)")
    }
}

/// The Server at the sidebar's foot: what it is doing, once, and under it the one detail that goes
/// with that: a download's percentage, the port served, or where to go. It opens the Server, held
/// while the Server shows.
private struct ServerCard: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let held = state.section == .server
        Button { state.section = .server } label: {
            HStack(spacing: zoomed(10)) {
                ServerIndicator()
                    .frame(width: zoomed(24), height: zoomed(14))
                VStack(alignment: .leading, spacing: zoomed(2)) {
                    Text(title)
                        .font(.appBody.weight(.semibold))
                    Text(detail)
                        .font(.appSubheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Its words change in place, as the card's under the Server's toolbar do.
                .transaction { $0.animation = nil }
            }
            .contentShape(.rect)
        }
        .buttonStyle(HoverStyle(padding: EdgeInsets(top: zoomed(15), leading: zoomed(10), bottom: zoomed(15), trailing: zoomed(10)),
                                shape: AnyShape(.rect(cornerRadius: zoomed(14))), held: held))
        .background(Color.contentSurface.opacity(0.7), in: .rect(cornerRadius: zoomed(14)))
        .overlay { RoundedRectangle(cornerRadius: zoomed(14)).strokeBorder(.separator) }
        .help("\(state.downloadStatus ?? state.status) (⌘1)")
        .accessibilityLabel("Server")
        .accessibilityValue(state.downloadStatus ?? state.status)
        .accessibilityAddTraits(held ? .isSelected : [])
    }

    private var title: String {
        state.installer.running ? state.serverTitle : state.serverStatus.phrase
    }

    private var detail: String {
        if state.installer.running {
            guard let progress = state.installer.progress, progress.total > 0 else { return String(localized: "Server") }
            return progress.fraction.formatted(.percent.precision(.fractionLength(0)))
        }
        let server = state.server
        return switch server.phase {
        case .starting: server.model.map(state.displayName(of:)) ?? server.step.title
        case .ready: String(localized: "Port \(String(server.settings.port))")
        case .stopping, .stopped, .failed: String(localized: "Manage models")
        }
    }
}

/// The Server's state as a light, a spinner while a model starts, or a download's ring.
struct ServerIndicator: View {
    @Environment(AppState.self) private var state
    /// The download's ring and the light: at the size drawn, in the sidebar.
    var ring = zoomed(11)
    var light = zoomed(6)

    var body: some View {
        if state.installer.running {
            if let progress = state.installer.progress, progress.total > 0 {
                Ring(fraction: progress.fraction, tint: Color.splash, size: ring)
            } else {
                ProgressView().controlSize(.mini)
            }
        } else {
            switch state.serverStatus.look {
            case .loading: ProgressView().controlSize(.mini)
            case .on: Light(size: light)
            case .asleep: Light(color: .splash.opacity(0.4), size: light)
            case .failed: Light(color: .red, size: light)
            case .off: Light(color: .secondary.opacity(0.5), size: light)
            }
        }
    }
}
