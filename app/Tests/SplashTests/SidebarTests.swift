import Foundation
import Testing

@testable import Splash

/// The sidebar's Library and what the chat list says of each chat.
@MainActor
struct SidebarTests {
    @Test func thePinnedFilterHoldsPinnedChatsAlone() {
        var pinned = Conversation(title: "Pinned")
        pinned.pinned = .now
        let chats = [pinned, Conversation(title: "Other")]
        #expect(chats.filter(ChatFilter.pinned.holds).map(\.title) == ["Pinned"])
        #expect(chats.filter(ChatFilter.all.holds).count == 2)
    }

    /// A new chat is not pinned: with the list on Pinned, its first message would never list it.
    @Test func aNewChatListsAllChats() {
        let (state, folder) = AppState.forTests()
        defer { try? FileManager.default.removeItem(at: folder) }
        state.chatFilter = .pinned
        state.newChat()
        #expect(state.chatFilter == .all)
    }

    @MainActor @Test func theClosedLaunchOptionsSayWhatTheMainOnesAreSetTo() {
        let family = ServeSettingsTests.moe
        var settings = ServeSettings(values: [:])
        #expect(LaunchOptions.summary(settings, for: family)
                == "Context length Auto · Memory limit Auto · Concurrency limit 4")
        settings["--max-memory"] = "32G"
        settings["--max-concurrent-requests"] = "8"
        #expect(LaunchOptions.summary(settings, for: family)
                == "Context length Auto · Memory limit 32 GB · Concurrency limit 8")
    }

    /// A value the model refuses is not what it starts on, so the closed card doesn't say it.
    @Test func theClosedLaunchOptionsSayAutoForAValueTheModelRefuses() {
        var settings = ServeSettings(values: [:])
        settings["--max-context"] = "2097152"
        #expect(LaunchOptions.summary(settings, for: ServeSettingsTests.moe).hasPrefix("Context length Auto ·"))
    }

    @Test func theClosedLaunchOptionsSayAnyOtherMainOptionSet() throws {
        var settings = ServeSettings(values: [:])
        let toggle = try #require(LaunchOptions.options(.main, for: ServeSettingsTests.moe).dropFirst(3).first {
            if case .toggle = $0.kind { true } else { false }
        })
        #expect(!LaunchOptions.summary(settings, for: ServeSettingsTests.moe).contains(toggle.title))
        settings[toggle.flag] = ""
        #expect(LaunchOptions.summary(settings, for: ServeSettingsTests.moe).contains(toggle.title))
    }

    /// A pinned chat is under no day's heading, so yesterday's can't be told by its time alone.
    @Test func aPinnedChatOfYesterdayDoesNotReadAsOneOfToday() {
        let calendar = Calendar.current
        let now = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: .now)!
        var chat = Conversation(title: "Chat")
        chat.updated = calendar.date(byAdding: .day, value: -1, to: now)!
        let time = chat.updated.formatted(date: .omitted, time: .shortened)
        #expect(chat.when(now: now) == time)
        chat.pinned = now
        #expect(chat.when(now: now) != time)
    }

    @Test func aSuggestionNeverWritesOverWords() {
        let (state, folder) = AppState.forTests()
        defer { try? FileManager.default.removeItem(at: folder) }
        state.draft.suggest("Plan a week in Kyoto.")
        #expect(state.draft.text == "Plan a week in Kyoto.")
        state.draft.suggest("Explain what this Swift code does.")
        #expect(state.draft.text == "Plan a week in Kyoto.")
    }

    /// A start while a server runs would end it, as one that is recovering.
    @Test func theChatOffersAStartOnlyWhileNoServerRuns() async throws {
        let fake = try FakeRuntime("splash-chat-start", launcher: "stepped_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let state = try await ServerScreenTests.launchedWithModels(fake, families: ServerScreenTests.realisticFamilies)
        defer { state.quit() }
        state.options["--port"] = String(fake.port)
        let model = try #require(state.installed.first?.id)
        state.selection = model
        #expect(state.chatStarts == model)
        state.start(model)
        #expect(state.server.running && state.chatStarts == nil)
    }

    /// A context past the model's own window carries a caution, which the closed card shows too.
    @Test func theClosedLaunchOptionsStillWarn() {
        var settings = ServeSettings(values: [:])
        #expect(LaunchOptions.warnings(settings, for: ServeSettingsTests.moe).isEmpty)
        settings["--max-context"] = "524288"
        #expect(LaunchOptions.warnings(settings, for: ServeSettingsTests.moe).count == 1)
    }

    @Test func aChatsSnippetIsTheLastTextInOneLineWithoutMarkdownsMarks() {
        let conversation = Conversation(messages: [
            ChatMessage(role: .user, text: "Hello"),
            ChatMessage(role: .assistant, text: "## Install\n\n- Run **`splash serve`**\n> then ask", model: "example/Model"),
            ChatMessage(role: .assistant, text: ""),
        ])
        #expect(conversation.snippet == "Install Run splash serve then ask")
        #expect(conversation.model == "example/Model")
        #expect(Conversation().snippet.isEmpty && Conversation().model == nil)
    }
}
