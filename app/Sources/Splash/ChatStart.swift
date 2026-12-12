import SwiftUI

/// What a new chat shows over the composer: the mark, which moves while a model starts, what a
/// chat here is, what starts the model while none runs, and some things to ask, each of which
/// puts its words in the composer. A short window shows less of it, the mark always.
struct NewChatStart: View {
    var body: some View {
        ViewThatFits(in: .vertical) {
            content(words: true, ideas: true)
            content(words: true, ideas: false)
            content(words: false, ideas: false)
        }
        .padding(.horizontal, zoomed(32))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func content(words: Bool, ideas: Bool) -> some View {
        VStack(spacing: 0) {
            MarkBadge(size: words ? zoomed(96) : zoomed(44))
            if words {
                Text("Start a Conversation")
                    .font(.appTitle.weight(.bold))
                    .padding(.top, zoomed(18))
                Text("The model runs on this Mac. Your chats never leave it.")
                    .font(.appCallout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, zoomed(6))
                StartAction()
                    .padding(.top, zoomed(22))
            }
            if ideas {
                Ideas().padding(.top, zoomed(34))
            }
        }
    }
}

/// The mark on a tile of its own color: risen, rising and falling while a model starts, or a
/// warning where one failed.
struct MarkBadge: View {
    @Environment(AppState.self) private var state
    let size: CGFloat

    var body: some View {
        let look = state.serverStatus.look
        StatusMark(look: look == .off || look == .asleep ? .on : look, since: state.server.since, size: size * 0.64)
            .frame(width: size, height: size)
            .background(Color.splash.opacity(0.12), in: .rect(cornerRadius: size * 0.27))
    }
}

/// Starts the model picked where a new chat waits for one: its button, the start's progress, or
/// the way to the Server where there is none to start.
private struct StartAction: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let server = state.server
        Group {
            if server.answers {
                HStack(spacing: zoomed(6)) {
                    Light()
                    Text("Model ready").font(.appCallout).foregroundStyle(.secondary)
                }
            } else if server.phase == .starting {
                VStack(spacing: zoomed(6)) {
                    ProgressView(value: server.warmup.map { Double($0.steps_done) / Double(max($0.steps, 1)) })
                        .progressViewStyle(.linear)
                        .frame(width: zoomed(260))
                    Text(state.serverStatus.note ?? server.step.title)
                        .font(.appCallout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: zoomed(420))
                }
            } else if server.running {
                Text(state.serverStatus.phrase).font(.appCallout).foregroundStyle(.secondary)
            } else if let model = state.chatStarts {
                Button("Start \(state.displayName(of: model))") { state.start(model) }
                    .buttonStyle(.primary)
                    .controlSize(.large)
            } else {
                Button("Open Server") { state.section = .server }
                    .buttonStyle(.soft)
                    .controlSize(.large)
            }
        }
        // Changes at once, as the composer's words for the server do.
        .frame(minHeight: zoomed(44))
        .transaction { $0.animation = nil }
    }
}

/// Some things to ask, as cards, faded while the composer holds words, which one would write over.
private struct Ideas: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let ideas: [(title: String, prompt: String)] = [
            (String(localized: "Write something"), String(localized: "Help me write an email asking for a day off.")),
            (String(localized: "Explain code"), String(localized: "Explain what this Swift code does.")),
            (String(localized: "Make a plan"), String(localized: "Plan a week in Kyoto.")),
        ]
        HStack(alignment: .top, spacing: zoomed(16)) {
            ForEach(ideas, id: \.title) { idea in
                Button {
                    state.suggest(idea.prompt)
                } label: {
                    VStack(alignment: .leading, spacing: zoomed(5)) {
                        Text(idea.title).font(.appCallout.weight(.semibold))
                        Text(idea.prompt).font(.appCallout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    }
                    // As tall as the tallest of them.
                    .frame(maxWidth: .infinity, minHeight: zoomed(56), maxHeight: .infinity, alignment: .topLeading)
                    .contentShape(.rect)
                }
                .buttonStyle(HoverStyle(padding: EdgeInsets(top: zoomed(15), leading: zoomed(16), bottom: zoomed(15), trailing: zoomed(16)),
                                        shape: AnyShape(.rect(cornerRadius: zoomed(16)))))
                .overlay { RoundedRectangle(cornerRadius: zoomed(16)).strokeBorder(.separator) }
            }
        }
        .disabled(!state.canSuggest)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: zoomed(726))
    }
}

/// Over the composer of a conversation while no model answers: why, and Start, so that the chat
/// goes on from where it is.
struct StartBanner: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let server = state.server
        if let model = server.phase == .starting ? server.model : state.chatStarts {
            HStack(spacing: zoomed(10)) {
                if server.phase == .starting {
                    ProgressView().controlSize(.small)
                    Text("Starting \(state.displayName(of: model))…")
                    Spacer(minLength: zoomed(12))
                    Button("Cancel") { state.stop() }
                        .buttonStyle(.soft)
                } else {
                    Text("The model isn’t running. Start it to carry on this chat.")
                    Spacer(minLength: zoomed(12))
                    Button("Start") { state.start(model) }
                        .buttonStyle(.primary)
                }
            }
            .font(.appCallout)
            // In two lines where the narrowest window leaves no room for one.
            .lineLimit(2)
            .padding(.leading, zoomed(20))
            .padding(.trailing, zoomed(9))
            .padding(.vertical, zoomed(6))
            .frame(minHeight: zoomed(52))
            .background(Color.splash.opacity(0.1), in: .rect(cornerRadius: zoomed(16)))
            .overlay { RoundedRectangle(cornerRadius: zoomed(16)).strokeBorder(Color.splash.opacity(0.28)) }
            .transaction { $0.animation = nil }
        }
    }
}

extension AppState {
    /// The model the Chat offers to start: the one picked, while no server runs, so that the start
    /// ends none, as it would one that is recovering or stopping.
    var chatStarts: String? { server.running ? nil : selection.flatMap { canStart($0) ? $0 : nil } }
    /// A first message of attachments alone has no text, but still owns the draft until accepted.
    var canSuggest: Bool { !chats.sendingFirstMessage && draft.text.isEmpty }

    func suggest(_ prompt: String) {
        guard canSuggest else { return }
        draft.text = prompt
        draft.focus()
    }
}
