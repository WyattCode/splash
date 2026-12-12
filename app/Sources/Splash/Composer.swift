import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// The message being written in each chat, the open one's in the composer: its text and what is
/// attached to it, kept as files in the store's attachments folder as it attaches
/// (`ChatStore.attachments`), which become the message's once it is taken; one taken off goes.
/// Each chat has its own, so that what one holds, a message the server holds or one that comes
/// back, never shows in another's composer, to be sent there or mixed with what is written there.
/// The drafts that hold a message are kept on disk (`ChatStore.drafts`) and come back as the app
/// opens again.
@MainActor @Observable
final class Draft {
    /// What a chat's draft holds.
    private struct Kept {
        /// Which draft it is, for what is attached to it to join it wherever it has gone by the
        /// time it is kept (`carry`).
        let id = UUID()
        var text = ""
        var attachments: [Attachment] = []
        var thumbnails: [UUID: NSImage] = [:]
        var attaching = 0
        var notice: String?

        /// Whether it holds no message, nor one being attached.
        var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty && attaching == 0 }
    }

    /// What a draft keeps on disk: what was written and attached, not what is still being
    /// attached or what the composer says of it.
    private struct Saved: Codable, Equatable {
        var text: String
        var attachments: [Attachment]
    }

    /// The drafts, by their chat's conversation, nil for a new chat.
    private var drafts: [UUID?: Kept] = [:] { didSet { saveSoon() } }
    /// Where the drafts are kept (`ChatStore.drafts`).
    private let kept: URL
    /// The drafts as last written, by chat (`key`), and the write a change has asked for.
    @ObservationIgnored private var saved: [String: Saved] = [:]
    @ObservationIgnored private var restoredFiles = Set<String>()
    @ObservationIgnored private var saving: Task<Void, Never>?
    private(set) var readProblem: String?
    private(set) var saveProblem: String?
    /// The open chat, whose draft the composer shows.
    private let chat: @MainActor () -> UUID?

    var text: String {
        get { drafts[chat()]?.text ?? "" }
        set {
            guard newValue != text else { return }
            drafts[chat(), default: Kept()].text = newValue
            drafts[chat()]?.notice = nil
        }
    }
    var attachments: [Attachment] { drafts[chat()]?.attachments ?? [] }
    /// The images attached, as the composer shows them, by attachment.
    var thumbnails: [UUID: NSImage] { drafts[chat()]?.thumbnails ?? [:] }
    /// How many attached images are still being encoded and kept, which join `attachments` once
    /// they are.
    var attaching: Int { drafts[chat()]?.attaching ?? 0 }
    /// The attachment that joins its draft last, which the next one waits for.
    private var lastAttachment: Task<Void, Never>?
    /// Asks the text field for the keyboard; counts the requests.
    private(set) var focusRequests = 0
    /// What the composer says over the message until the draft changes or its message is taken:
    /// why the server refused what the draft holds or a reply asked again (`restore`), or a file
    /// that couldn't be attached. A message sent again says it until the server answers, rather
    /// than taking it away for the frames a refusal takes to say it again.
    var notice: String? { drafts[chat()]?.notice }
    /// Where attachments are kept.
    let files: URL

    /// `chat` tells the open chat, nil for a new one. The drafts `kept` holds come back, the
    /// images' thumbnails made again from their files.
    init(files: URL, kept: URL, chat: @escaping @MainActor () -> UUID?) {
        self.files = files
        self.kept = kept
        self.chat = chat
        load()
    }

    /// Only a missing file means no drafts. On a retry, preserve anything typed in the meantime.
    private func load() {
        let saved: [String: Saved]
        do {
            saved = try PropertyListDecoder().decode([String: Saved].self, from: Data(contentsOf: kept))
        } catch CocoaError.fileReadNoSuchFile {
            readProblem = nil
            return
        } catch {
            readProblem = error.localizedDescription
            return
        }
        // Only "new" means nil. Validate the whole file before restoring anything, including
        // two spellings of the same UUID, so no draft loses its place or its attachments.
        var seen = Set<UUID?>()
        for key in saved.keys {
            let id = UUID(uuidString: key)
            guard (key == "new" || id != nil), seen.insert(id).inserted else {
                readProblem = String(localized: "The drafts file contains an invalid or duplicate chat ID.")
                return
            }
        }
        guard !seen.contains(where: { drafts[$0]?.isEmpty == false }) else {
            readProblem = String(localized: "A saved draft conflicts with a new one. Copy and clear the new draft, then try again.")
            return
        }
        readProblem = nil
        self.saved = saved
        restoredFiles = savedFiles
        for (key, draft) in saved {
            let chat = UUID(uuidString: key)
            var restored = Kept()
            restored.text = draft.text
            restored.attachments = draft.attachments
            for attachment in draft.attachments where attachment.kind == .image {
                restored.thumbnails[attachment.id] = NSImage(contentsOf: files.appending(path: attachment.file))
            }
            drafts[chat] = restored
        }
    }

    /// A chat's name in the file of drafts.
    private static func key(_ chat: UUID?) -> String { chat?.uuidString ?? "new" }

    /// The chats that have a draft, one emptied by typing too.
    var chats: Set<UUID> { Set(drafts.keys.compactMap { $0 }) }

    /// A sent message may still have an older copy here until the next successful save.
    var savedFiles: Set<String> { Set(saved.values.flatMap { $0.attachments.map(\.file) }) }

    /// Nil when the store cannot safely decide which attachments are unused.
    var attachmentFiles: Set<String>? {
        guard readProblem == nil else { return nil }
        return Set(drafts.values.flatMap { $0.attachments.map(\.file) })
    }

    func retrySaving() {
        if readProblem != nil { load() }
        save()
    }

    /// Writes the drafts 1 s after the last change: it bounds what a crash loses to a second, and
    /// writes once a pause in the typing, never a keystroke.
    private func saveSoon() {
        saving?.cancel()
        saving = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.save()
        }
    }

    /// Writes the drafts that hold a message now, if they changed: a second after the last change
    /// (`saveSoon`), and as the app quits.
    func save() {
        saving?.cancel()
        saving = nil
        var now: [String: Saved] = [:]
        for (chat, draft) in drafts
        where !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.attachments.isEmpty {
            now[Self.key(chat)] = Saved(text: draft.text, attachments: draft.attachments)
        }
        guard now != saved else { saveProblem = nil; return }
        // Never replace a file whose contents we couldn't recover.
        guard readProblem == nil else { saveProblem = readProblem; return }
        do {
            try FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PropertyListEncoder().encode(now).write(to: kept, options: .atomic)
            saved = now
            saveProblem = nil
        } catch {
            saveProblem = error.localizedDescription
        }
    }

    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty }

    func focus() { focusRequests += 1 }

    /// Attaches `images` in a form the server takes: at most 2048 pixels on the long side (its
    /// limit is about four million pixels), PNG when they have transparency and JPEG otherwise.
    /// They are encoded away from the main thread, which a photo would hold for a tenth of a second
    /// or more, and join the draft in the order they were attached.
    func attach(_ images: [NSImage], unreadable: Int = 0) {
        let sources = images.compactMap { $0.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        let missed = images.count - sources.count + unreadable
        guard !sources.isEmpty else {
            if missed > 0 { drafts[chat(), default: Kept()].notice = Self.unattached(missed) }
            return
        }
        let draft = startAttaching(sources.count)
        let files = files
        let encoding = Task.detached(priority: .userInitiated) {
            sources.compactMap { source in Self.encoded(source).flatMap { Self.kept($0, in: files) } }
        }
        let previous = lastAttachment
        lastAttachment = Task {
            await previous?.value
            let encoded = await encoding.value
            update(draft) { draft in
                for (attachment, data) in encoded {
                    draft.attachments.append(attachment)
                    draft.thumbnails[attachment.id] = NSImage(data: data)
                }
                draft.attaching -= sources.count
                let failed = missed + sources.count - encoded.count
                if failed > 0 { draft.notice = Self.unattached(failed) }
            }
        }
    }

    private static func unattached(_ failed: Int) -> String {
        failed == 1 ? String(localized: "An image couldn’t be attached") : String(localized: "\(failed) images couldn’t be attached")
    }

    /// Attaches the PDFs at `urls` as they are, with their names and pages, read and kept away from
    /// the main thread, in the order they were attached; one PDFKit can't open still attaches, for
    /// the server to say why.
    func attach(pdfs urls: [URL]) {
        guard !urls.isEmpty else { return }
        let draft = startAttaching(urls.count)
        let files = files
        let reading = Task.detached(priority: .userInitiated) { urls.map { ($0, Self.keptPDF($0, in: files)) } }
        let previous = lastAttachment
        lastAttachment = Task {
            await previous?.value
            let read = await reading.value
            update(draft) { draft in
                draft.attachments += read.compactMap(\.1)
                draft.attaching -= urls.count
                let failed = read.filter { $0.1 == nil }.map { $0.0.lastPathComponent }
                if let first = failed.first {
                    draft.notice = failed.count == 1 ? String(localized: "“\(first)” couldn’t be read") : String(localized: "\(failed.count) PDFs couldn’t be read")
                }
            }
        }
    }

    /// Counts `count` attachments under way in the open chat's draft, and names the draft, which
    /// they join once kept, in whichever chat it is by then (`update`).
    private func startAttaching(_ count: Int) -> UUID {
        var draft = drafts[chat()] ?? Kept()
        draft.attaching += count
        drafts[chat()] = draft
        return draft.id
    }

    /// Changes draft `id` in whichever chat it is now, a new chat it went with (`carry`) or its
    /// own; nothing where it is gone, with its chat deleted (`forget`).
    private func update(_ id: UUID, _ change: (inout Kept) -> Void) {
        guard let found = drafts.first(where: { $0.value.id == id }) else { return }
        change(&drafts[found.key]!)
    }

    /// The record of the PDF at `url`, kept as a file in `files`; nil where it can't be read or
    /// kept.
    nonisolated private static func keptPDF(_ url: URL, in files: URL) -> Attachment? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let attachment = Attachment(kind: .pdf, type: "application/pdf", bytes: data.count, name: url.lastPathComponent,
                                    pages: PDFDocument(data: data)?.pageCount)
        return attachment.write(data, in: files) ? attachment : nil
    }

    /// Only a new, unsaved attachment is ours alone. A saved draft may be a copy of a sent
    /// message if the app closed or a save failed. Launch reclaims files no longer referenced.
    func remove(at index: Int) {
        let chat = chat()
        guard let attachment = drafts[chat]?.attachments.remove(at: index) else { return }
        drafts[chat]?.thumbnails[attachment.id] = nil
        drafts[chat]?.notice = nil
        guard !restoredFiles.contains(attachment.file), !savedFiles.contains(attachment.file) else { return }
        let file = files.appending(path: attachment.file)
        Task.detached { try? FileManager.default.removeItem(at: file) }
    }

    /// The message as it is sent: the text without the space around it, and what is attached.
    var message: (text: String, attachments: [Attachment]) {
        (text.trimmingCharacters(in: .whitespacesAndNewlines), attachments)
    }

    /// Takes the message out of `chat`'s draft, the chat it was sent in, leaving the draft empty:
    /// it is its conversation's from then on (`AppState.sendDraft`), and its attachments' files
    /// with it.
    func take(from chat: UUID?) {
        drafts[chat] = nil
    }

    /// Takes `chat`'s draft into the new chat, without what the composer said of it there, as a
    /// draft the composer says to start a new chat for goes with one (`AppState.newChat`). A new chat
    /// that holds a draft of its own keeps it, and `chat` its own: neither is lost or joined.
    func carry(from chat: UUID?) {
        guard let chat, var draft = drafts[chat], drafts[nil].map(\.isEmpty) ?? true else { return }
        draft.notice = nil
        drafts[chat] = nil
        drafts[nil] = draft
    }

    /// Forgets the drafts of `chats`, deleted (`AppState.delete`). An attachment of theirs still
    /// being encoded joins no draft once kept (`update`), and its file goes as the next launch
    /// finds no chat naming it (`ChatStore.adoptFiles`).
    func forget(_ chats: Set<UUID>) {
        for chat in chats { drafts[chat] = nil }
    }

    /// Takes back `refused`, what a request that came to nothing gives back, in its chat's draft:
    /// the text the draft gave up before what was typed there since, a blank line apart, its
    /// attachments before those attached since, and why, where there is a why.
    func restore(_ refused: ChatStore.Refused) {
        var draft = drafts[refused.conversation] ?? Kept()
        if !refused.text.isEmpty {
            draft.text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? refused.text : "\(refused.text)\n\n\(draft.text)"
        }
        draft.attachments.insert(contentsOf: refused.attachments, at: 0)
        for attachment in refused.attachments where attachment.kind == .image {
            draft.thumbnails[attachment.id] = NSImage(contentsOf: files.appending(path: attachment.file))
        }
        draft.notice = refused.reason
        drafts[refused.conversation] = draft
        focus()
    }

    /// The record of image `data`, kept as a file in `files`, with the data; nil where it can't be
    /// written.
    nonisolated private static func kept(_ data: Data, in files: URL) -> (Attachment, Data)? {
        let attachment = Attachment.image(data)
        return attachment.write(data, in: files) ? (attachment, data) : nil
    }

    nonisolated private static func encoded(_ source: CGImage) -> Data? {
        let scale = min(1, 2048 / Double(max(source.width, source.height)))
        let width = Int(Double(source.width) * scale), height = Int(Double(source.height) * scale)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { return nil }
        context.cgContext.interpolationQuality = .high
        context.cgContext.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        let opaque = source.alphaInfo == .none || source.alphaInfo == .noneSkipFirst || source.alphaInfo == .noneSkipLast
        return opaque
            ? bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
            : bitmap.representation(using: .png, properties: [:])
    }
}

/// Where a message is written, the open chat's draft: the text and the images attached; under them
/// what the Server runs, how much of the model's context the next prompt takes, how much the model
/// thinks, and Send, or Stop while the open chat's request is under way. While the server has yet
/// to take a new chat's first message (`AppState.sendDraft`), the new chat's composer holds the
/// message as it was sent: its text and attachments stay and take no change, by typing, pasting,
/// dropping or their buttons, so that what the chat opens with, or a refusal leaves, is what was
/// sent, and an attachment's file is there for the request to read; Stop gives the message back to
/// edit. The composer looks as it did, but for Stop: dimmed meanwhile, its controls would blink at
/// each message the server takes or refuses at once.
struct Composer: View {
    @Environment(AppState.self) private var state
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var draft: Draft
    @State private var picking = false

    var body: some View {
        let images = state.server.acceptsImages
        let held = state.chats.sendingFirstMessage
        VStack(alignment: .leading, spacing: zoomed(10)) {
            if let notice = draft.notice {
                // As a reply says why it stopped short.
                Label {
                    Text(notice).foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                }
                .font(.system(size: zoomed(12)))
            }
            if !draft.attachments.isEmpty {
                Attachments(draft: draft, held: held)
            }
            ComposerField(text: $draft.text, chat: state.chats.selection, focusRequests: draft.focusRequests,
                          yields: state.terminalShows, held: held,
                          placeholder: String(localized: "Message Splash"), submit: state.sendDraft, cancel: stop, acceptsImages: images && !held,
                          attach: { draft.attach($0, unreadable: $1) }, attachPDFs: { draft.attach(pdfs: $0) })
            // As the server's stage changes them (`MainView`), a control that goes goes at once, and
            // one that comes fades in once those beside it have moved, as a row of a page does: as
            // a switch began, the model's words slid over Attach Images fading out.
            HStack(spacing: zoomed(6)) {
                // Only for a model that sees images and reads PDFs.
                if images {
                    Button { if !held { picking = true } } label: { Image(systemName: "plus").font(.system(size: zoomed(17))).frame(width: zoomed(26), height: zoomed(26)) }
                        .foregroundStyle(.secondary)
                        .help("Attach Images or PDFs")
                        .accessibilityLabel("Attach Images or PDFs")
                        .transition(Motion.comingAndGoing)
                }
                EngineSlot()
                Spacer(minLength: zoomed(12))
                if state.showsContext {
                    ContextRing(usage: state.contextUsage)
                        .transition(Motion.comingAndGoing)
                }
                EffortMenu()
                // Send turns into Stop at once, as a control's title changes.
                Button { if streaming { state.chats.stop() } else { state.sendDraft() } } label: {
                    Image(systemName: streaming ? "stop.fill" : "arrow.up")
                        .font(.system(size: streaming ? zoomed(13) : zoomed(17), weight: streaming ? .bold : .semibold))
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(InkCircle())
                .disabled(!streaming && !state.canSendDraft)
                .keyboardShortcut(streaming ? KeyboardShortcut(".", modifiers: .command) : nil)
                .help(streaming ? String(localized: "Stop") : help)
                .accessibilityLabel(streaming ? "Stop" : "Send")
            }
            .buttonStyle(.hover)
            // The first control's glyph on the text's edge.
            .padding(.leading, -zoomed(9))
            .animation(Motion.settle, value: state.showsContext)
        }
        .padding(.horizontal, zoomed(22))
        .padding(.vertical, zoomed(18))
        .background(colorScheme == .dark ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.background),
                    in: .rect(cornerRadius: zoomed(26)))
        .overlay { RoundedRectangle(cornerRadius: zoomed(26)).strokeBorder(.separator) }
        .shadow(color: .black.opacity(0.06), radius: zoomed(14), y: 4)
        // What it holds comes and goes at once, and its height with it, whatever else moves: a
        // line over its text that faded in would leave an empty row meanwhile.
        .transaction(value: Contents(text: draft.text, attachments: draft.attachments.map(\.id), notice: draft.notice)) {
            $0.animation = nil
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.image, .pdf], allowsMultipleSelection: true) { result in
            let urls = (try? result.get()) ?? []
            let pdfs = urls.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .pdf) == true }
            let files = urls.filter { !pdfs.contains($0) }
            let images = files.compactMap(NSImage.init(contentsOf:))
            draft.attach(images, unreadable: files.count - images.count)
            draft.attach(pdfs: pdfs)
        }
        // The ring counts the next prompt as it is written.
        .onChange(of: state.contextRequest, initial: true) { _, request in
            state.chatContext.refresh(request)
        }
    }

    /// What the composer holds, which it takes at once.
    private struct Contents: Equatable {
        let text: String
        let attachments: [UUID]
        let notice: String?
    }

    /// Whether a request is under way that Stop stops here (`ChatStore.answering`).
    private var streaming: Bool { state.chats.answering }

    private var help: String {
        if !state.server.answers { return String(localized: "Available once a model is running") }
        if draft.attaching > 0 { return String(localized: "Reading the attachments…") }
        if let streaming = state.chats.streaming, streaming != state.chats.selection {
            let title = state.chats.conversations.first { $0.id == streaming }?.title ?? ""
            return title.isEmpty ? String(localized: "Wait for the reply in another chat") : String(localized: "Wait for the reply in “\(title)”")
        }
        if let problem = state.attachmentProblem { return problem }
        if let note = state.overflow?.note { return note }
        return String(localized: "Send")
    }

    /// Stops the open chat's request, the way Escape cancels; false when none is under way.
    private func stop() -> Bool {
        guard streaming else { return false }
        state.chats.stop()
        return true
    }
}

/// How much of the model's context the next prompt takes, as a ring filling clockwise: in the
/// secondary color while it leaves room for a reply, orange once it leaves less than the reply
/// allowance, red once the context cannot hold it; empty, with no help, until the chat's prompt is
/// first counted. Its help gives the exact figures.
private struct ContextRing: View {
    let usage: ContextUsage?

    var body: some View {
        Ring(fraction: usage?.fraction ?? 0, tint: tint, size: zoomed(18))
            // Room around the ring for the pointer to find its help.
            .padding(zoomed(5))
            .contentShape(.rect)
            .animation(Motion.settle, value: usage)
            .help(usage?.explanation ?? "")
            .accessibilityElement()
            .accessibilityLabel("Context")
            .accessibilityValue(usage?.explanation ?? "")
    }

    private var tint: AnyShapeStyle {
        switch usage?.level ?? .normal {
        case .normal: AnyShapeStyle(.secondary)
        case .tight: AnyShapeStyle(.orange)
        case .full: AnyShapeStyle(.red)
        }
    }
}

/// How full something is, as a ring that `fraction`, from 0 to 1, fills in `tint` from the top
/// clockwise, over a faint track, `size` points across: the context in the Chat's composer
/// (`ContextRing`), and a download in the sidebar and the Server's button (`ServerIndicator`).
struct Ring<Tint: ShapeStyle>: View {
    let fraction: Double
    let tint: Tint
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 2)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }
}

/// The send and stop button: a circle, the composer's one solid element, in the mark's color, the
/// app's one accent, while it can send or stop; gray while it can't.
private struct InkCircle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.background)
            .frame(width: zoomed(38), height: zoomed(38))
            .background(isEnabled ? AnyShapeStyle(Color.splash) : AnyShapeStyle(.tertiary), in: .circle)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// What the Server runs, at the composer's start: the model's name and the mark showing what it
/// does, or why nothing answers. It opens the models on this Mac, the one that runs checked, to
/// start one or switch to it, as the menu bar's panel does (`AppState.choose`), each where it can
/// start now (`AppState.canStart`), and Manage Models…, which opens the Server; with no model on
/// this Mac, or none it can start now, as while the Keychain refuses the API key, it opens the
/// Server itself.
private struct EngineSlot: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let server = state.server
        let name = server.model.map(state.displayName(of:)) ?? ""
        let words = switch server.phase {
        case .ready where !server.recovering: name
        case .stopped: state.installed.isEmpty ? String(localized: "No model on this Mac") : String(localized: "No model running")
        default: state.status
        }
        let mark = StatusMark(look: state.serverStatus.look, since: server.since, size: zoomed(17))
        if !state.installed.contains(where: { state.canStart($0.id) }) {
            Button { state.section = .server } label: {
                HStack(spacing: zoomed(6)) {
                    mark
                    Text(words).foregroundStyle(.secondary).contentTransition(.identity)
                    Text("Open Server").foregroundStyle(.tint)
                }
                .font(.appCallout)
                .lineLimit(1)
            }
            .help("Open Server (⌘1)")
        } else {
            // The models by their ids, and Manage Models… by an empty one, which no model has.
            let models = state.installed.map { model in
                PopupItem(id: model.id, title: state.displayName(of: model.id), disabled: !state.canStart(model.id))
            }
            PopupMenu(header: String(localized: "Model"), items: models + [PopupItem(id: "", title: String(localized: "Manage Models…"), separated: true)],
                      chosen: state.checkedModel, above: true) { choice in
                if choice.isEmpty { state.section = .server } else { state.choose(choice) }
            } label: {
                HStack(spacing: zoomed(6)) {
                    mark
                    // In place, as a control's title changes: cross-faded as the server's stage
                    // changed, the words of a switch drew over those of the model before.
                    Text(words).foregroundStyle(.secondary).contentTransition(.identity)
                    MenuChevron()
                }
                .font(.appCallout)
                .lineLimit(1)
                // At its end, as the Server button cuts the model's name.
                .truncationMode(.tail)
                .padding(.horizontal, zoomed(10))
                .padding(.vertical, zoomed(8))
                // The mark, the words and the chevron change places within the slot at once as
                // the words change, while the slot moves whole with the controls beside it: on the
                // server's stage's animation, the chevron trailed words that grew and drew over
                // them, and the mark trailed words that moved and drew over their first letter.
                // Only then, so that the mark's pose, which follows in an update of its own, keeps
                // its animation.
                .transaction(value: words) { $0.animation = nil }
                .geometryGroup()
            }
            .help("Start or Switch Models")
            .accessibilityLabel("Model")
            .accessibilityValue(words)
        }
    }
}

/// How much the model thinks, which a click changes, as its template tells efforts apart (its
/// levels, or thinking on or off), its default marked. A model that decides itself shows nothing.
private struct EffortMenu: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if state.server.phase == .ready, let reasoning = state.server.reasoning, let thinks = reasoning.thinks {
            let levels = !reasoning.efforts.isEmpty
            // The choice that leaves the effort to the model: its default, by name where it has one.
            let initial = !thinks ? "none" : levels ? reasoning.default ?? "" : "on"
            let choices = (levels ? reasoning.efforts.reversed() : ["on"])
                + (levels && reasoning.default == nil && thinks ? [""] : []) + ["none"]
            let chosen = state.effort.isEmpty ? initial : !levels && state.effort != "none" ? "on" : state.effort
            PopupMenu(header: String(localized: "Thinking"), items: choices.map { choice in
                // The default's own item is named Default already.
                PopupItem(id: choice, title: Self.title(choice), badge: choice == initial && !choice.isEmpty ? String(localized: "Default") : nil)
            }, chosen: chosen, above: true) { choice in
                // On, for a model whose thinking is only on or off, is any effort but none.
                state.effort = choice == initial ? "" : choice == "on" ? "medium" : choice
            } label: {
                HStack(spacing: zoomed(4)) {
                    Text(Self.title(chosen))
                    MenuChevron()
                }
                .font(.appCallout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, zoomed(10))
                .padding(.vertical, zoomed(8))
            }
            .fixedSize()
            .transition(Motion.comingAndGoing)
            .help("How much the model thinks before it answers")
            .accessibilityLabel("Thinking")
            .accessibilityValue(Self.title(chosen))
        }
    }

    /// An effort's name.
    private static func title(_ effort: String) -> String {
        switch effort {
        case "": String(localized: "Default")
        case "on": String(localized: "Thinking")
        case "none": String(localized: "No Thinking")
        case "minimal": String(localized: "Minimal")
        case "low": String(localized: "Low")
        case "medium": String(localized: "Medium")
        case "high": String(localized: "High")
        case "xhigh": String(localized: "Extra High")
        case "max": String(localized: "Max")
        default: effort.capitalized
        }
    }
}

/// What is attached to a draft, each with a button that takes it off, unless the message is held
/// as it was sent (`Composer`): an image as itself, a PDF as its name and pages, in red where the
/// model's limits leave it out. Each has a hairline, so that a white one keeps its edge on the
/// composer, and its button a solid disc, which stands out over any image in either appearance.
private struct Attachments: View {
    @Environment(AppState.self) private var state
    let draft: Draft
    let held: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: zoomed(8)) {
                ForEach(Array(draft.attachments.enumerated()), id: \.element.id) { index, attachment in
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if attachment.kind == .pdf {
                                document(attachment)
                            } else if let image = draft.thumbnails[attachment.id] {
                                Image(nsImage: image)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: zoomed(56), height: zoomed(56))
                            }
                        }
                        .clipShape(.rect(cornerRadius: zoomed(10)))
                        .overlay { RoundedRectangle(cornerRadius: zoomed(10)).strokeBorder(.separator) }
                        Button { if !held { draft.remove(at: index) } } label: {
                            Image(systemName: "xmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .buttonStyle(.borderless)
                        .offset(x: zoomed(6), y: -zoomed(6))
                        .accessibilityLabel(attachment.kind == .pdf ? "Remove PDF" : "Remove Image")
                    }
                }
            }
            .padding(.top, zoomed(6))
            .padding(.trailing, zoomed(6))
        }
    }
}

extension Attachments {
    /// A PDF's chip: its glyph, name and pages, which show in red where the model's limits leave
    /// it out by itself.
    private func document(_ attachment: Attachment) -> some View {
        let over = AppState.attachmentProblem([attachment], vision: true, limits: state.server.limits) != nil
        return HStack(spacing: zoomed(8)) {
            Image(systemName: "doc.text").font(.system(size: zoomed(22), weight: .light)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: zoomed(2)) {
                Text(attachment.name ?? "PDF").font(.appCallout).lineLimit(1).truncationMode(.middle)
                Text(attachment.details)
                    .font(.appCaption)
                    .foregroundStyle(over ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            }
        }
        .padding(.horizontal, zoomed(10))
        .frame(maxWidth: zoomed(200), minHeight: zoomed(56), maxHeight: zoomed(56), alignment: .leading)
        .background(.quaternary.opacity(0.5))
    }
}

/// The message's text view: Return sends and Shift-Return starts a new line, and Escape stops the
/// reply, after the input method has finished what it composes; pasted and dropped images and PDF
/// files attach when the model takes them. It is as tall as its text, from one line to 220 points, past which
/// the text scrolls.
private struct ComposerField: NSViewRepresentable {
    @Binding var text: String
    /// The chat whose draft `text` is, nil for a new chat.
    let chat: UUID?
    let focusRequests: Int
    /// Whether a terminal of the drawer shows, which keeps the keyboard as the field shows
    /// (`AppState.terminalShows`).
    let yields: Bool
    /// Whether the text is held as it was sent (`Composer`): it takes no edit, and keeps the
    /// keyboard, so that Escape stops the request.
    let held: Bool
    let placeholder: String
    let submit: () -> Void
    let cancel: () -> Bool
    /// Whether images and PDFs attach: the model takes them, and the message is not held.
    let acceptsImages: Bool
    /// Takes images, and how many of those chosen could not be read.
    let attach: ([NSImage], Int) -> Void
    let attachPDFs: ([URL]) -> Void
    var size = zoomed(16)

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// `view`'s lines, those typed and those to come, as far apart as a message's sent.
    private static func space(_ view: NSTextView) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = zoomed(3)
        view.defaultParagraphStyle = paragraph
        view.typingAttributes[.paragraphStyle] = paragraph
        view.textStorage.map { $0.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: $0.length)) }
    }

    /// The text's height as the view lays it out, at its width; a change of its height asks again
    /// (`MessageTextView.setFrameSize`).
    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let view = scroll.documentView as? NSTextView, let container = view.textContainer,
              let layout = view.layoutManager else { return nil }
        layout.ensureLayout(for: container)
        let height = layout.usedRect(for: container).height + view.textContainerInset.height * 2
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? scroll.frame.width
        return CGSize(width: width, height: min(max(height, zoomed(32)), zoomed(220)))
    }

    func makeNSView(context: Context) -> NSScrollView {
        // TextKit 1: the height is measured with its layout manager.
        let view = MessageTextView(usingTextLayoutManager: false)
        view.delegate = context.coordinator
        view.coordinator = context.coordinator
        view.placeholder = placeholder
        view.font = .systemFont(ofSize: size)
        view.textColor = .labelColor
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isContinuousSpellCheckingEnabled = true
        view.textContainerInset = NSSize(width: 0, height: zoomed(6))
        // As a message reads once sent.
        Self.space(view)
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.registerForDraggedTypes([.fileURL, .png, .tiff])
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.field = self
        guard let view = scroll.documentView as? MessageTextView else { return }
        if view.font?.pointSize != size {
            view.font = .systemFont(ofSize: size)
            view.textContainerInset = NSSize(width: 0, height: zoomed(6))
            Self.space(view)
            view.needsDisplay = true
        }
        // Only a change made elsewhere, as sending the message clears it, or another chat's
        // draft goes to the view: the view's own edits are in `text` already, and what the input
        // method composes is in the view alone until it is committed. Another chat's draft goes
        // even where its text is the same, so that no edit made in one chat is undone in another.
        if text != context.coordinator.published || chat != context.coordinator.chat {
            context.coordinator.published = text
            context.coordinator.chat = chat
            // A change made here is no edit to undo.
            view.string = text
            context.coordinator.undo.removeAllActions()
        }
        if context.coordinator.focusRequests != focusRequests {
            // A request made before the field showed, as for the Chat a window opens on, gives way
            // to a terminal shown with it; one made since takes the keyboard.
            let pending = !context.coordinator.shown
            context.coordinator.focusRequests = focusRequests
            if !(pending && yields) {
                DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
            }
        }
        context.coordinator.shown = true
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var field: ComposerField
        var focusRequests = 0
        /// Whether the field has shown, past its first update.
        var shown = false
        /// The text the view and the draft last agreed on, and the chat whose draft it is.
        var published = ""
        var chat: UUID?
        /// The field's own edits, which a message sent or another chat opened clears.
        let undo = UndoManager()

        init(_ field: ComposerField) {
            self.field = field
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            published = view.string
            field.text = view.string
        }

        func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            !field.held
        }

        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    view.insertNewlineIgnoringFieldEditor(nil)
                } else {
                    field.submit()
                }
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                // Stops a reply; else does nothing, rather than open the text view's completions.
                _ = field.cancel()
                return true
            default:
                return false
            }
        }
    }
}

private final class MessageTextView: NSTextView {
    weak var coordinator: ComposerField.Coordinator?
    var placeholder = ""

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? .systemFont(ofSize: zoomed(15)),
                                                         .foregroundColor: NSColor.placeholderTextColor]
        placeholder.draw(at: NSPoint(x: textContainerInset.width, y: textContainerInset.height), withAttributes: attributes)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    // The view is as tall as its text laid out: an edit, what the input method composes, or a new
    // width that wraps it differently. The field takes the new height in the layout that follows,
    // before the window shows it, rather than scrolling its text a line meanwhile.
    override func setFrameSize(_ size: NSSize) {
        let height = frame.height
        super.setFrameSize(size)
        if frame.height != height { enclosingScrollView?.invalidateIntrinsicContentSize() }
    }

    // A plain-text view turns Paste off for a clipboard of image data alone.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), holdsAttachments(.general) { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func paste(_ sender: Any?) {
        if attach(from: .general) { return }
        pasteAsPlainText(sender)
    }

    // A text view takes only text it can read; images and PDFs it takes here, when the model
    // takes them.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        holdsAttachments(sender.draggingPasteboard) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        holdsAttachments(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        attach(from: sender.draggingPasteboard) || super.performDragOperation(sender)
    }

    /// Attaches what `pasteboard` holds to attach (`holdsAttachments`): its image and PDF files,
    /// or, with none, its images; false when it holds none.
    private func attach(from pasteboard: NSPasteboard) -> Bool {
        guard holdsAttachments(pasteboard) else { return false }
        let pdfs = (pasteboard.readObjects(forClasses: [NSURL.self], options: Self.pdfFiles) as? [URL]) ?? []
        // A file comes with a picture of itself, which is no image to attach.
        let files = pasteboard.canReadObject(forClasses: [NSURL.self], options: Self.files)
            ? (pasteboard.readObjects(forClasses: [NSURL.self], options: Self.imageFiles) as? [URL]) ?? []
            : nil
        let images = files?.compactMap(NSImage.init(contentsOf:)) ?? (pasteboard.readObjects(forClasses: [NSImage.self]) as? [NSImage]) ?? []
        let unreadable = (files?.count ?? images.count) - images.count
        guard !images.isEmpty || !pdfs.isEmpty || unreadable > 0 else { return false }
        if !images.isEmpty || unreadable > 0 { coordinator?.field.attach(images, unreadable) }
        if !pdfs.isEmpty { coordinator?.field.attachPDFs(pdfs) }
        return true
    }

    /// Whether `pasteboard` holds something to attach, when the model takes images and PDFs: image
    /// or PDF files, or images without text, as copied rich text comes with a picture of itself.
    /// Told by their types alone: Paste's menu item and every move of a drag ask, so nothing is
    /// read until they are attached.
    private func holdsAttachments(_ pasteboard: NSPasteboard) -> Bool {
        guard coordinator?.field.acceptsImages == true else { return false }
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: Self.files) { return true }
        return pasteboard.string(forType: .string) == nil && pasteboard.canReadObject(forClasses: [NSImage.self])
    }

    private static let imageFiles: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingContentsConformToTypes: [UTType.image.identifier]]
    private static let pdfFiles: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingContentsConformToTypes: [UTType.pdf.identifier]]
    private static let files: [NSPasteboard.ReadingOptionKey: Any] =
        [.urlReadingContentsConformToTypes: [UTType.image.identifier, UTType.pdf.identifier]]
}
