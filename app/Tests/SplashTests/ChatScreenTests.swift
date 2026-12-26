import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Splash

/// The Chat's motion, frame by frame, in the pictures its window draws.
@MainActor
@Suite(.serialized)
struct ChatScreenTests {
    @Test func theComposersWordsChangeInPlaceAsTheServerStops() async throws {
        let fake = try FakeRuntime("splash-chat-words", launcher: "stepped_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let state = try await ServerScreenTests.launchedWithModels(fake)
        defer { state.quit() }
        state.options["--port"] = String(fake.port)
        for step in ["loaded", "warm"] { FileManager.default.createFile(atPath: fake.root.appending(path: step).path, contents: nil) }
        state.start("unsloth/flint-GGUF:UD-Q4_K_XL")
        try await waitFor(state.server.phase == .ready, "ready")
        state.section = .chat
        let window = await Snapshot.window(MainView().environment(state), size: ServerPictures.size, appearance: .aqua)
        defer { window.orderOut(nil) }
        pump(0.5)
        let field = try Self.field(in: window)
        // The row under the text past Attach Images: the mark, the words and the menu's chevron.
        let slot = CGRect(x: field.minX + 22, y: window.frame.height - field.minY + 8, width: 300, height: 30)
        let stop = try await Self.frames(of: window) { state.stop() }
        let limit = 1.5 * max(Self.fading(stop.before, slot, window), Self.fading(stop.after, slot, window))
        let drawn = stop.drawn.map { Self.fading($0, slot, window) }
        #expect(drawn.allSatisfy { $0 <= limit }, "faint ink against full, per frame: \(drawn), at most \(limit)")
    }
}

extension ChatScreenTests {
    @Test func theComposersMarkMovesWithItsWords() async throws {
        let fake = try FakeRuntime("splash-chat-mark", launcher: "stepped_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let state = try await ServerScreenTests.launchedWithModels(fake)
        defer { state.quit() }
        state.options["--port"] = String(fake.port)
        let steps = ["loaded", "warm"].map { fake.root.appending(path: $0) }
        for step in steps { FileManager.default.createFile(atPath: step.path, contents: nil) }
        state.start("mlx-community/Qwen3.8-27B-4bit")
        try await waitFor(state.server.phase == .ready, "ready")
        for step in steps { try FileManager.default.removeItem(at: step) }
        state.section = .chat
        let window = await Snapshot.window(MainView().environment(state), size: ServerPictures.size, appearance: .aqua)
        defer { window.orderOut(nil) }
        pump(0.5)
        let field = try Self.field(in: window)
        // The row under the text, from Attach Images to well short of the controls at its end.
        let row = CGRect(x: field.minX - 10, y: window.frame.height - field.minY + 8, width: 330, height: 30)
        /// The width in points of the row's ink: whatever is not the composer's white.
        func span(_ picture: NSBitmapImageRep) -> CGFloat {
            let scale = CGFloat(picture.pixelsHigh) / window.frame.height, color = Self.colors(of: picture)
            let inked = (Int(row.minX * scale)..<Int(row.maxX * scale)).filter { x in
                (Int(row.minY * scale)..<Int(row.maxY * scale)).contains { y in
                    let (r, g, b) = color(x, y)
                    return (r + g + b) / 3 < 0.8 || max(r, g, b) - min(r, g, b) > 0.15
                }
            }
            return CGFloat((inked.last ?? 0) - (inked.first ?? 0)) / scale
        }
        let frames = try await Self.frames(of: window) { state.choose("unsloth/flint-GGUF:UD-Q4_K_XL") }
        let settled = span(frames.after)
        let drawn = frames.drawn.map(span)
        #expect(drawn.allSatisfy { abs($0 - settled) <= 2 }, "the slot's span per frame \(drawn), settled \(settled)")
    }
}

extension ChatScreenTests {
    /// A new chat's first message leaves the window as it was until the server takes it. While the
    /// server holds the message, every frame is the window before Send but for the button, Stop
    /// since; and as the server refuses it, the list and the toolbar stay as they were and the
    /// composer stays, saying why over its text. With the chat opened and listed at Send, a row
    /// came into the list and a title into the toolbar, and a refusal took them back.
    @Test func aFirstMessageTheServerRefusesLeavesTheWindowAsItWas() async throws {
        let fake = try FakeRuntime("splash-chat-refused", launcher: "chat_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let state = try await Self.chatting(fake)
        defer { state.quit() }
        let window = await Snapshot.window(MainView().environment(state), size: FirstMessagePictures.size, appearance: .aqua)
        defer { window.orderOut(nil) }
        state.draft.text = FirstMessagePictures.draft
        state.draft.attach([try #require(NSImage(data: Showcase.picture))])
        try await waitFor(state.draft.attachments.count == 1, "the attachment")
        pump(0.5)
        let field = try Self.field(in: window)
        let size = window.frame.size
        // The button's square, at the end of the row of controls under the text.
        let button = CGRect(x: field.maxX - 40, y: size.height - field.minY, width: 48, height: 60)
        let sidebar = CGRect(x: 0, y: 60, width: sidebarWidth, height: size.height - 60)
        let toolbar = CGRect(x: 0, y: 0, width: size.width, height: 50)
        func picture() async throws -> NSBitmapImageRep { try #require(await Snapshot.picture(of: window)) }
        let before = try await picture()
        for step in ["hold", "refuse"] { FileManager.default.createFile(atPath: fake.root.appending(path: step).path, contents: nil) }
        state.sendDraft()
        pump(0.03)
        let text = try #require(window.contentView?.firstTextView)
        text.insertText(" And more.", replacementRange: NSRange(location: NSNotFound, length: 0))
        text.setMarkedText("zai", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(text.string == FirstMessagePictures.draft && !text.hasMarkedText() && state.draft.text == FirstMessagePictures.draft)
        // The app takes in what the server says in a turn of its own on the main actor.
        var held: [Int] = []
        for _ in 0..<8 {
            pump(0.03)
            await Task.yield()
            held.append(Self.unlike(try await picture(), before, in: CGRect(origin: .zero, size: size), but: button, window))
        }
        #expect(state.chats.streaming != nil && held.allSatisfy { $0 == 0 },
                "pixels unlike the window before Send, the button apart, per frame while the server holds the message: \(held)")
        #expect(Self.unlike(try await picture(), before, in: button, window) > 0, "Stop, since Send")

        try FileManager.default.removeItem(at: fake.root.appending(path: "hold"))
        // `mark` counts the yellow pixels of the refusal line's mark.
        var refused: [(list: Int, toolbar: Int, composer: CGFloat, mark: Int?)] = []
        let deadline = ContinuousClock.now + .seconds(10)
        var since = 0
        while since < 8 {
            try #require(ContinuousClock.now < deadline, "timed out waiting for the refusal")
            pump(0.03)
            await Task.yield()
            if state.chats.streaming == nil { since += 1 }
            let drawn = try await picture()
            let scale = CGFloat(drawn.pixelsHigh) / size.height, color = Self.colors(of: drawn)
            let mark = (Int(60 * scale)..<drawn.pixelsHigh).reduce(0) { count, y in
                count + (Int((field.minX - 2) * scale)..<Int((field.minX + 22) * scale)).count { x in
                    color(x, y).0 - color(x, y).2 > 0.08
                }
            }
            refused.append((Self.unlike(drawn, before, in: sidebar, window), Self.unlike(drawn, before, in: toolbar, window),
                            try Self.field(in: window).minY - field.minY, since > 0 ? mark : nil))
        }
        #expect(state.draft.notice == "This message is longer than the model’s context." && state.draft.text == FirstMessagePictures.draft)
        #expect(!state.chats.answering && state.canSendDraft)
        text.insertText(" And more.", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(state.draft.text == FirstMessagePictures.draft + " And more." && state.draft.notice == nil)
        #expect(refused.allSatisfy { $0.list == 0 && $0.toolbar == 0 }, "the list and the toolbar through the refusal: \(refused)")
        #expect(refused.allSatisfy { $0.composer == 0 }, "the composer's text against where it was, per frame: \(refused.map(\.composer))")
        let marks = refused.compactMap(\.mark)
        #expect(marks.count == 8 && marks.allSatisfy { $0 > 20 && $0 == marks.last }, "its mark's pixels, per frame from the refusal: \(marks)")
    }
}

extension ChatScreenTests {
    /// A new chat's composer keeps its text in its place as what is over its text comes and goes:
    /// a picture and a PDF attached, the line that says why the server refused the message, gone
    /// as the text changes, back, a picture attached under it, and gone with an attachment taken
    /// off, the last ones taken off. In every frame drawn through each, the text starts where it
    /// did; what comes grows the composer up. A click on the text reaches it, in a new chat and in a
    /// conversation. A draft as
    /// tall as the composer takes, with all of that over it, still fits the least window, the
    /// mark under the toolbar and the button over the window's foot.
    @Test func aNewChatsTextKeepsItsPlaceAsWhatIsOverItComesAndGoes() async throws {
        let fake = try FakeRuntime("splash-chat-over-text", launcher: "chat_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let state = try await Self.chatting(fake)
        defer { state.quit() }
        let window = await Snapshot.window(MainView().environment(state), size: FirstMessagePictures.size, appearance: .aqua)
        defer { window.orderOut(nil) }
        state.draft.text = FirstMessagePictures.draft
        pump(0.5)
        let start = try Self.field(in: window)
        let refuse = fake.root.appending(path: "refuse")
        /// The text's top in every frame drawn as `change` is made, until `done` and 0.3 s more.
        func tops(_ change: () throws -> Void, until done: () -> Bool) async throws -> [CGFloat] {
            try change()
            var tops: [CGFloat] = []
            let deadline = ContinuousClock.now + .seconds(10)
            var after = 0
            while after < 15 {
                try #require(ContinuousClock.now < deadline, "timed out")
                pump(0.02)
                await Task.yield()
                tops.append(try Self.field(in: window).maxY)
                if done() { after += 1 }
            }
            return tops
        }
        let steps: [(String, () throws -> Void, () -> Bool)] = [
            ("a picture attached", { state.draft.attach([try #require(NSImage(data: Showcase.picture))]) },
             { state.draft.attachments.count == 1 }),
            ("a PDF attached", { state.draft.attach(pdfs: [try Showcase.pdf(pages: 12, at: fake.root.appending(path: "documents/Kyoto itinerary.pdf"))]) },
             { state.draft.attachments.count == 2 }),
            ("refused", {
                FileManager.default.createFile(atPath: refuse.path, contents: nil)
                state.sendDraft()
            }, { state.chats.streaming == nil && state.draft.notice != nil }),
            ("its reason gone as the text changes", { state.draft.text += " " }, { state.draft.notice == nil }),
            ("refused again", { state.sendDraft() }, { state.chats.streaming == nil && state.draft.notice != nil }),
            ("a picture attached under the reason", { state.draft.attach([try #require(NSImage(data: Showcase.picture))]) },
             { state.draft.attachments.count == 3 && state.draft.notice != nil }),
            ("the PDF taken off, and the reason", { state.draft.remove(at: 1) }, { state.draft.notice == nil && state.draft.attachments.count == 2 }),
            ("the pictures taken off", {
                state.draft.remove(at: 1)
                state.draft.remove(at: 0)
            }, { state.draft.attachments.isEmpty }),
        ]
        for (what, change, done) in steps {
            let tops = try await tops(change, until: done)
            #expect(tops.allSatisfy { $0 == start.maxY }, "\(what): the text's top per frame \(tops), before \(start.maxY)")
        }
        // A click on the text reaches it, in a new chat and in a conversation.
        #expect(try Self.clicksReachTheText(in: window), "in a new chat")
        state.chats.selection = try #require(state.chats.conversations.first { $0.title == "Kyoto in spring" }).id
        pump(1)
        #expect(try Self.clicksReachTheText(in: window), "at the foot")
        state.chats.newChat()
        pump(1)

        // The least window, a draft taller than the composer takes, all of it over the text.
        window.setContentSize(CGSize(width: leastWindowWidth, height: 560))
        state.draft.text = Array(repeating: "Another line of the plan, to see what fits.", count: 20).joined(separator: "\n")
        state.draft.attach([try #require(NSImage(data: Showcase.picture))])
        state.draft.attach(pdfs: [try Showcase.pdf(pages: 12, at: fake.root.appending(path: "documents/Kyoto itinerary.pdf"))])
        try await waitFor(state.draft.attachments.count == 2, "the attachments")
        state.sendDraft()
        try await waitFor(state.chats.streaming == nil && state.draft.notice != nil, "the refusal")
        pump(0.5)
        let field = try Self.field(in: window)
        let picture = try #require(await Snapshot.picture(of: window))
        let scale = CGFloat(picture.pixelsHigh) / window.frame.height, color = Self.colors(of: picture)
        /// The rows of the mark's color down the window at `x`, in the window's points from its top.
        func teal(at x: CGFloat) -> [CGFloat] {
            (0..<picture.pixelsHigh).filter { y in
                let (r, g, b) = color(Int(x * scale), y)
                return g - r > 0.3 && b > 0.4
            }.map { CGFloat($0) / scale }
        }
        // The button's middle is 14 points in from the text's end.
        let mark = teal(at: field.midX).filter { $0 < window.frame.height - field.maxY }, button = teal(at: field.maxX - 14)
        #expect(mark.count > 5 && mark.allSatisfy { $0 >= 52 }, "the mark, under the toolbar: \(mark.first ?? -1)")
        // The composer keeps an inset and margin of 36 points under it at the foot.
        #expect(button.count > 5 && (button.last ?? .infinity) <= window.frame.height - 36, "the button, over the foot: \(button.last ?? -1)")
    }

    @Test func theTitleFadesInAtItsPlaceAsItsChatOpens() async throws {
        let opening = try await Self.opening("splash-chat-title-place")
        let before = Self.colors(of: opening.before.toolbar), still = Self.colors(of: opening.still.toolbar)
        let wide = opening.still.toolbar.pixelsWide, high = opening.still.toolbar.pixelsHigh
        func light(_ color: (Double, Double, Double)) -> Double { (color.0 + color.1 + color.2) / 3 }
        // Where the title is once still, and a pixel around, for its edges.
        var place = Set<Int>(), first = Int.max
        for y in 0..<high {
            for x in 0..<wide where abs(light(still(x, y)) - light(before(x, y))) > 0.02 {
                first = min(first, x)
                for (dx, dy) in [(0, 0), (1, 0), (-1, 0), (0, 1), (0, -1)] { place.insert((y + dy) * wide + x + dx) }
            }
        }
        // Within the point the toolbar rounds to.
        let scale = CGFloat(wide) / Self.toolbarPart.width, from = CGFloat(first) / scale
        let divider = sidebarWidth - Self.toolbarPart.minX
        #expect(place.count > 500 && abs(from - divider) <= 1, "the title, once still, from \(from), the divider at \(divider)")
        func astray(_ picture: NSBitmapImageRep) -> Int {
            let color = Self.colors(of: picture)
            return (0..<high).reduce(0) { count, y in
                count + (0..<wide).count { x in abs(light(color(x, y)) - light(before(x, y))) > 0.06 && !place.contains(y * wide + x) }
            }
        }
        let frames = opening.drawn.map { (ms: $0.ms, astray: astray($0.toolbar)) }
        #expect(frames.allSatisfy { $0.astray == 0 }, "pixels inked where the title is not once still, per frame: \(frames)")
    }

    /// The composer's card is as tall as what it holds as its chat opens: in every frame the window
    /// draws once the server has taken a new chat's first message, the card is as tall as it is
    /// once still, empty, and its row of controls, its button, never moves up. Changing its height
    /// on an animation, the card drew empty and tall, 240 points shrinking to 110 over 60 ms.
    @Test func theComposerIsAsTallAsWhatItHoldsAsItsChatOpens() async throws {
        let opening = try await Self.opening("splash-chat-card")
        let before = try #require(Self.card(in: opening.before.card), "the card before")
        let still = try #require(Self.card(in: opening.still.card), "the card once still")
        #expect(before.height > still.height + 100, "the card before, \(before), and once still, \(still)")
        let frames = opening.drawn.map { (ms: $0.ms, card: Self.card(in: $0.card)) }
        let kept = zip(opening.drawn, frames).filter { $1.card == nil }.map { drawn, _ in
            let file = FileManager.default.temporaryDirectory.appending(path: "composer-card-\(drawn.ms)ms-\(UUID().uuidString).png")
            try? drawn.card.representation(using: .png, properties: [:])?.write(to: file)
            return file.path(percentEncoded: false)
        }
        #expect(frames.allSatisfy { $0.card.map { abs($0.height - still.height) <= 2 } ?? false },
                "the card per frame, \(frames), once still \(still); the frames without one in \(kept)")
        let buttons = [before.button] + frames.compactMap(\.card?.button)
        #expect(zip(buttons, buttons.dropFirst()).allSatisfy { $1 >= $0 - 1 }, "its button per frame from before: \(buttons)")
    }

    /// The card's height, between its hairlines, and its button's middle, in the window's points from its top.
    static func card(in strip: NSBitmapImageRep) -> (height: CGFloat, button: CGFloat)? {
        let scale = CGFloat(strip.pixelsWide) / cardEnd.width, color = colors(of: strip)
        let rows = 0..<strip.pixelsHigh
        let teal = rows.filter { y in
            let (r, g, b) = color(Int((cardEnd.width - 30) * scale), y)
            return g - r > 0.3 && b > 0.4
        }
        guard let first = teal.first, let last = teal.last else { return nil }
        // Sampled across the empty margin: at 1x a rounded corner can lose the stroke to antialiasing.
        let margin = Int((cardEnd.width - 15) * scale)..<Int((cardEnd.width - 10) * scale)
        func ink(_ x: Int, _ y: Int) -> Double {
            guard rows.contains(y) else { return 0 }
            let (r, g, b) = color(x, y)
            return max(r, g, b) - min(r, g, b) < 0.04 && (r + g + b) / 3 > 0.5 ? 1 - (r + g + b) / 3 : 0
        }
        func hairline(_ y: Int) -> Bool {
            margin.count { ink($0, y) + ink($0, y + 1) > 0.06 } >= 2
        }
        guard let top = rows.prefix(first).last(where: hairline), let bottom = rows.suffix(from: last).first(where: hairline)
        else { return nil }
        return (CGFloat(bottom - top) / scale, cardEnd.minY + CGFloat(first + last) / 2 / scale)
    }

    /// The column at the end of the composer's card in a window of `FirstMessagePictures.size`, the
    /// sidebar shown, from under the toolbar down, in the window's points from its top left: its
    /// button, 30 points in from the card's end, and the room past it, 10 points in.
    static let cardEnd = CGRect(x: cardTrailing - 40, y: 52, width: 40, height: FirstMessagePictures.size.height - 52)

    /// Where the composer's card ends in that window: the column beside the sidebar and the list,
    /// the card centered in it, 32 points in from its edges.
    private static var cardTrailing: CGFloat {
        let content = FirstMessagePictures.size.width - sidebarWidth - 1
        return sidebarWidth + 1 + (content + min(790, content - 64)) / 2
    }

    /// What a window draws as the server takes a new chat's first message: in the toolbar from
    /// the sidebar's divider to past the title at its widest, where the chat's title comes
    /// (`toolbarPart`); and the column at the composer's end (`cardEnd`).
    struct Parts {
        let toolbar: NSBitmapImageRep
        let card: NSBitmapImageRep
    }

    /// The toolbar from the sidebar's divider to past the title at its widest, 360 points from
    /// it, in the window's points from its top left; short of the list's title before the divider,
    /// whose count the new chat changes.
    static let toolbarPart = CGRect(x: sidebarWidth - 4, y: 0, width: 424, height: 52)

    /// What a window draws as the server takes a new chat's first message, which it refused before.
    struct Opening {
        let before: Parts
        var drawn: [(ms: Int, toolbar: NSBitmapImageRep, card: NSBitmapImageRep)] = []
        var still: Parts
    }

    static func opening(_ name: String) async throws -> Opening {
        let fake = try FakeRuntime(name, launcher: "chat_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let state = try await chatting(fake)
        defer { state.quit() }
        let window = await Snapshot.window(MainView().environment(state), size: FirstMessagePictures.size, appearance: .aqua)
        defer { window.orderOut(nil) }
        state.draft.text = FirstMessagePictures.draft
        state.draft.attach([try #require(NSImage(data: Showcase.picture))])
        state.draft.attach(pdfs: [try Showcase.pdf(pages: 12, at: fake.root.appending(path: "documents/Kyoto itinerary.pdf"))])
        try await waitFor(state.draft.attachments.count == 2, "the attachments")
        let refuse = fake.root.appending(path: "refuse"), wait = fake.root.appending(path: "wait")
        FileManager.default.createFile(atPath: refuse.path, contents: nil)
        state.sendDraft()
        try await waitFor(state.chats.streaming == nil && state.draft.notice != nil, "the refusal")
        try FileManager.default.removeItem(at: refuse)
        FileManager.default.createFile(atPath: wait.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: wait) }
        pump(0.5)
        let size = window.frame.size
        let toolbar = toolbarPart
        /// Drawing the whole window takes longer than the frames are apart.
        func picture(_ rect: CGRect) throws -> NSBitmapImageRep {
            let frame = try #require(window.contentView?.superview)
            let area = frame.convert(CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height), from: nil)
            let bitmap = try #require(frame.bitmapImageRepForCachingDisplay(in: area))
            frame.cacheDisplay(in: area, to: bitmap)
            return bitmap
        }
        func parts() throws -> Parts { Parts(toolbar: try picture(toolbar), card: try picture(cardEnd)) }
        var opening = Opening(before: try parts(), still: try parts())
        state.sendDraft()
        try await waitFor(state.chats.selection != nil, "the server to take the message")
        let start = ContinuousClock.now
        for ms in [0, 25, 50, 75, 100, 150, 240, 480] {
            while ContinuousClock.now < start + .milliseconds(ms) { pump(0.005) }
            // What the window's own views queue for the main actor.
            await Task.yield()
            let elapsed = (ContinuousClock.now - start).components
            let drawn = try parts()
            opening.drawn.append((Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000), drawn.toolbar, drawn.card))
        }
        // Still once two pictures 0.3 s apart are alike, however long a slow Mac takes to draw the
        // title's fade.
        func bytes(_ picture: NSBitmapImageRep) -> Data { Data(bytes: picture.bitmapData!, count: picture.bytesPerRow * picture.pixelsHigh) }
        for _ in 0..<100 {
            pump(0.3)
            await Task.yield()
            let now = try parts()
            let alike = bytes(now.toolbar) == bytes(opening.still.toolbar)
            opening.still = now
            if alike { break }
        }
        return opening
    }
}

extension ChatScreenTests {
    /// An app on `fake`, a `chat_server`, with a model running and chats of several days, one pinned.
    static func chatting(_ fake: FakeRuntime) async throws -> AppState {
        let chats = [("Kyoto in spring", 0), ("Why is the sea salty?", 0), ("Bread recipe", 1), ("Explain KV cache paging", 3),
                     ("Release notes", 9), ("Tax questions", 40)]
        for (index, (title, days)) in chats.enumerated() {
            let conversation = Conversation(title: title, updated: .now - Double(days * 86_400 + index * 60),
                                            messages: [ChatMessage(role: .user, text: title), ChatMessage(role: .assistant, text: "Yes.")],
                                            pinned: title == "Release notes" ? .now : nil)
            try JSONEncoder().encode(conversation).write(to: fake.chats.appending(path: "\(conversation.id.uuidString).json"))
        }
        // Installed, so that its name opens the models' menu.
        try fake.install("example/Model")
        let state = fake.state()
        await state.launch()
        state.server.start("example/Model", settings: ServeSettings(values: ["--port": String(fake.port)]))
        try await waitFor(state.server.phase == .ready, "ready")
        state.section = .chat
        return state
    }

    /// How many pixels of `picture` differ from `other` in `rect` but `hole`, in `window`'s points from its top left.
    static func unlike(_ picture: NSBitmapImageRep, _ other: NSBitmapImageRep, in rect: CGRect, but hole: CGRect = .null,
                       _ window: NSWindow) -> Int {
        let scale = CGFloat(picture.pixelsHigh) / window.frame.height, size = picture.bitsPerPixel / 8
        guard let one = picture.bitmapData, let two = other.bitmapData, picture.bytesPerRow == other.bytesPerRow,
              picture.pixelsHigh == other.pixelsHigh else { return .max }
        func pixels(_ rect: CGRect) -> (x: Range<Int>, y: Range<Int>) {
            (max(0, Int(rect.minX * scale))..<min(picture.pixelsWide, Int(rect.maxX * scale)),
             max(0, Int(rect.minY * scale))..<min(picture.pixelsHigh, Int(rect.maxY * scale)))
        }
        let area = pixels(rect), apart = hole.isNull ? nil : pixels(hole)
        var count = 0
        for y in area.y {
            let row = y * picture.bytesPerRow
            for x in area.x where !(apart.map { $0.x.contains(x) && $0.y.contains(y) } ?? false) {
                if memcmp(one + row + x * size, two + row + x * size, size) != 0 { count += 1 }
            }
        }
        return count
    }
}

/// Draws a new chat's first message to `first-message-*.png` in `SPLASH_APP_SNAPSHOTS`, to review its motion.
@MainActor
@Suite(.serialized, .enabled(if: Snapshot.directory != nil))
struct FirstMessagePictures {
    /// A window a little under the size the app first opens at.
    static let size = CGSize(width: 1120, height: 780)
    static let draft = """
        Plan a week in Kyoto in early April for the two of us.
        We land at Kansai on the 3rd, like walking more than museums, and want one day trip out of the city.
        Start from the attached itinerary, and say what the picture adds.
        """

    @Test func aRefusalAStopAndATakeFrameByFrame() async throws {
        let directory = try #require(Snapshot.directory)
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let fake = try FakeRuntime("splash-first-message-pictures", launcher: "chat_server")
            defer { try? FileManager.default.removeItem(at: fake.root) }
            let state = try await ChatScreenTests.chatting(fake)
            defer { state.quit() }
            state.transcript.page.load()
            Snapshot.drawsOffScreen(try #require(state.transcript.page.webView))
            let window = await Snapshot.window(MainView().environment(state), size: Self.size, appearance: appearance)
            defer { window.orderOut(nil) }
            state.draft.text = Self.draft
            pump(0.5)
            let pdf = try Showcase.pdf(pages: 12, at: fake.root.appending(path: "documents/Kyoto itinerary.pdf"))
            func signal(_ step: String) { FileManager.default.createFile(atPath: fake.root.appending(path: step).path, contents: nil) }
            func clear(_ step: String) throws { try FileManager.default.removeItem(at: fake.root.appending(path: step)) }
            func frames(_ name: String, at percents: [Int] = [0, 25, 50, 75, 100, 200, 500]) async {
                let start = ContinuousClock.now
                for percent in percents {
                    while ContinuousClock.now < start + .milliseconds(percent * 24 / 10) { pump(0.005) }
                    try? await Snapshot.picture(of: window)?.representation(using: .png, properties: [:])?
                        .write(to: directory.appending(path: "first-message-\(name)-\(percent)-\(suffix).png"))
                }
            }
            func until(_ condition: () -> Bool, _ what: String) async throws {
                let deadline = ContinuousClock.now + .seconds(30)
                while !condition() {
                    try #require(ContinuousClock.now < deadline, "timed out waiting for \(what)")
                    pump(0.002)
                    await Task.yield()
                }
            }
            await frames("0-new", at: [0])
            state.draft.attach([try #require(NSImage(data: Showcase.picture))])
            try await until({ state.draft.attachments.count == 1 }, "the picture")
            await frames("0a-picture")
            state.draft.attach(pdfs: [pdf])
            try await until({ state.draft.attachments.count == 2 }, "the PDF")
            await frames("0b-pdf")
            signal("hold")
            signal("refuse")
            state.sendDraft()
            await frames("1-send")
            try clear("hold")
            try await until({ state.chats.streaming == nil }, "the refusal")
            await frames("2-refused")
            state.chats.selection = state.chats.conversations.first { $0.title == "Kyoto in spring" }?.id
            await frames("2a-other-chat")
            state.chats.newChat()
            await frames("2b-new-chat-again")
            signal("hold")
            state.sendDraft()
            await frames("3-send-again")
            state.chats.stop()
            try await until({ state.chats.streaming == nil }, "the stop")
            await frames("4-stopped")
            try clear("refuse")
            signal("wait")
            state.sendDraft()
            await frames("5-send-once-more")
            try clear("hold")
            try await until({ state.chats.selection != nil }, "the server to take the message")
            await frames("6-taken")
            try clear("wait")
            try await until({ state.chats.streaming == nil && state.chats.current?.title == "A Title" }, "the reply and its title")
            await frames("7-answered", at: [500])
            state.chats.newChat()
            await frames("8-new-chat")
            state.draft.attach([try #require(NSImage(data: Showcase.picture))])
            try await until({ state.draft.attachments.count == 1 }, "the picture")
            await frames("9-picture")
            state.draft.remove(at: 0)
            await frames("9a-taken-off")
            state.draft.text = Array(repeating: "Another line of the plan, to see what fits.", count: 20).joined(separator: "\n")
            state.draft.attach([try #require(NSImage(data: Showcase.picture))])
            state.draft.attach(pdfs: [pdf])
            try await until({ state.draft.attachments.count == 2 }, "the attachments")
            await frames("10-tall", at: [500])
            window.setContentSize(CGSize(width: 800, height: 560))
            await frames("10a-tall-least", at: [500])
        }
    }
}

extension ChatScreenTests {
    /// A new chat opened from a conversation takes its transcript away at once, rather than fading
    /// it out under what a new chat shows; the composer stays at the foot.
    @Test func aNewChatTakesTheTranscriptAwayAtOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "splash-chat-swap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let conversation = Conversation(title: "Kyoto in spring", messages: [
            ChatMessage(role: .user, text: "Tell me about Kyoto in spring."),
            ChatMessage(role: .assistant, text: String(repeating: "Cherry blossoms line the river in early April. ", count: 40)),
        ])
        try JSONEncoder().encode(conversation).write(to: folder.appending(path: "\(conversation.id.uuidString).json"))
        let state = AppState.forTests(in: folder, runtime: Showcase.runtime)
        state.chats.selection = conversation.id
        state.section = .chat
        state.transcript.page.load()
        let webView = try #require(state.transcript.page.webView)
        let window = await Snapshot.window(ChatScreen().environment(state), size: ServerPictures.size, appearance: .aqua)
        defer { window.orderOut(nil) }
        try await waitFor(webView.window === window)
        func shown() -> Double {
            guard webView.window != nil else { return 0 }
            var opacity = 1.0, view: NSView? = webView
            while let next = view {
                opacity *= Double(next.alphaValue) * Double(next.layer?.presentation()?.opacity ?? next.layer?.opacity ?? 1)
                view = next.superview
            }
            return opacity
        }
        func frames() throws -> [(shown: Double, composer: CGFloat)] {
            try (0..<16).map { _ in
                pump(0.03)
                return (shown(), try Self.field(in: window).minY)
            }
        }
        state.chats.newChat()
        let opening = try frames()
        #expect(opening.allSatisfy { $0.shown == 0 }, "the transcript as a new chat opens: \(opening)")
        pump(0.5)
        let foot = try Self.field(in: window).minY
        state.chats.selection = conversation.id
        let returning = try frames()
        pump(0.5)
        #expect((opening + returning).allSatisfy { $0.composer == foot }, "the composer stays at the foot: \(returning)")
        #expect(shown() == 1)
    }
}

extension ChatScreenTests {
    @Test func theListsRowsNeverDrawOverEachOther() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "splash-chat-list-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let titles = ["Weekly groceries", "Release notes", "Why is the sea salty?", "Kyoto in spring", "Bread recipe",
                      "Explain KV cache paging", "SwiftUI transactions", "Birthday ideas", "Tax questions", "Garden planning",
                      "Rust lifetimes", "Marathon training", "Moving checklist", "Night sky settings", "Old project ideas",
                      "Learning Japanese", "Laptop comparison", "Wedding speech", "Cover letter", "Sourdough starter"]
        let days = [9, 3, 0, 0, 1, 3, 4, 5, 6, 10, 12, 15, 20, 25, 40, 60, 90, 120, 200, 300]
        for (index, title) in titles.enumerated() {
            let conversation = Conversation(title: title, updated: .now - Double(days[index] * 86_400 + index * 60),
                                            messages: [ChatMessage(role: .user, text: title), ChatMessage(role: .assistant, text: "Yes.")],
                                            pinned: index < 2 ? .now - Double(index * 60) : nil)
            try JSONEncoder().encode(conversation).write(to: folder.appending(path: "\(conversation.id.uuidString).json"))
        }
        let state = AppState.forTests(in: folder)
        func id(_ title: String) throws -> UUID { try #require(state.chats.conversations.first { $0.title == title }).id }
        state.chats.selection = try id("Why is the sea salty?")
        state.section = .chat
        let window = await Snapshot.window(ChatScreen().environment(state), size: CGSize(width: 900, height: 600), appearance: .aqua)
        defer { window.orderOut(nil) }
        pump(0.5)
        let list = CGRect(x: 18, y: 140, width: 240, height: 440)
        /// The tallest line of dark ink in the list, in points; the open row's highlight is lighter.
        func tallest(_ picture: NSBitmapImageRep) -> CGFloat {
            let scale = CGFloat(picture.pixelsHigh) / window.frame.height, color = Self.colors(of: picture)
            var run = 0, longest = 0
            for y in Int(list.minY * scale)..<Int(list.maxY * scale) {
                let inked = (Int(list.minX * scale)..<Int(list.maxX * scale)).contains { x in
                    let (r, g, b) = color(x, y)
                    return max(r, g, b) - min(r, g, b) < 0.08 && (r + g + b) / 3 < 0.75
                }
                run = inked ? run + 1 : 0
                longest = max(longest, run)
            }
            return CGFloat(longest) / scale
        }
        /// The list in `picture`, a row of pixels at a time.
        func rows(_ picture: NSBitmapImageRep) -> [Data] {
            let scale = CGFloat(picture.pixelsHigh) / window.frame.height, data = picture.bitmapData!
            let start = Int(list.minX * scale) * picture.bitsPerPixel / 8, length = Int(list.width * scale) * picture.bitsPerPixel / 8
            return (Int(list.minY * scale)..<Int(list.maxY * scale)).map { Data(bytes: data + $0 * picture.bytesPerRow + start, count: length) }
        }
        func check(_ what: String, _ change: () throws -> Void) async throws {
            var thrown: (any Error)?
            let frames = try await Self.frames(of: window) { do { try change() } catch { thrown = error } }
            if let thrown { throw thrown }
            let line = max(tallest(frames.before), tallest(frames.after)) + 2
            let drawn = frames.drawn.map(tallest)
            #expect(drawn.allSatisfy { $0 <= line }, "\(what): the tallest line of ink per frame \(drawn), a title's \(line)")
            let ending = rows(frames.after)
            let unlike = frames.drawn.map { zip(rows($0), ending).count { $0 != $1 } }
            #expect(unlike.allSatisfy { $0 == 0 }, "\(what): rows of pixels unlike the list as it ends, per frame: \(unlike)")
        }
        try await check("pinning a chat of yesterday") { state.chats.pin(try id("Bread recipe"), true) }
        try await check("unpinning it") { state.chats.pin(try id("Bread recipe"), false) }
        try await check("deleting a chat") { state.chats.delete([try id("Birthday ideas")]) }
        func scrollViews(in view: NSView) -> [NSScrollView] {
            view.subviews.flatMap { ($0 as? NSScrollView).map { [$0] + scrollViews(in: $0) } ?? scrollViews(in: $0) }
        }
        let content = try #require(window.contentView)
        let sidebar = try #require(scrollViews(in: content).first {
            let frame = $0.convert($0.bounds, to: nil)
            return frame.maxX <= chatListWidth + 1
        })
        sidebar.scroll(by: 200)
        pump(0.3)
        try await check("pinning a chat above the screen") { state.chats.pin(try id("Kyoto in spring"), true) }
    }
}

extension ChatScreenTests {
    @Test func theTitleShowsAsTheChatShowsInAnOpenWindow() async throws {
        let fake = try FakeRuntime("splash-chat-title", launcher: "stepped_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let conversation = Conversation(title: "Kyoto in spring", messages: [
            ChatMessage(role: .user, text: "Tell me about Kyoto in spring."), ChatMessage(role: .assistant, text: "Blossoms."),
        ])
        try JSONEncoder().encode(conversation).write(to: fake.chats.appending(path: "\(conversation.id.uuidString).json"))
        let state = try await ServerScreenTests.launchedWithModels(fake)
        defer { state.quit() }
        state.chats.selection = conversation.id
        /// The title's dark pixels in the toolbar past the Chat's switch, and where they start, in points.
        func title(in window: NSWindow) async throws -> (ink: Int, start: CGFloat) {
            // Waiting lets the main actor run what the probe queues for it.
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(100))
                window.layoutIfNeeded()
                window.displayIfNeeded()
                pump(0.02)
            }
            let picture = try #require(await Snapshot.picture(of: window))
            let scale = CGFloat(picture.pixelsHigh) / window.frame.height, color = Self.colors(of: picture)
            var ink = 0, start = Int.max
            for y in Int(10 * scale)..<Int(44 * scale) {
                for x in Int((sidebarWidth - 4) * scale)..<Int((sidebarWidth + 300) * scale) {
                    let (r, g, b) = color(x, y)
                    if (r + g + b) / 3 < 0.4 {
                        ink += 1
                        start = min(start, x)
                    }
                }
            }
            return (ink, CGFloat(start) / scale)
        }
        state.section = .chat
        let opened = await Snapshot.window(MainView().environment(state), size: ServerPictures.size, appearance: .aqua)
        let shown = try await title(in: opened)
        opened.orderOut(nil)
        state.section = .server
        let window = await Snapshot.window(MainView().environment(state), size: ServerPictures.size, appearance: .aqua)
        defer { window.orderOut(nil) }
        pump(0.5)
        state.section = .chat
        let swapped = try await title(in: window)
        #expect(shown.ink > 50 && shown.start > sidebarWidth, "in a window opened on the Chat: \(shown)")
        #expect(swapped.ink > shown.ink / 2 && swapped.start == shown.start, "in a window open on the Server: \(swapped), opened on the Chat: \(shown)")
    }
}

extension ChatScreenTests {
    @Test func aLongTitleLeavesTheToolbarsButtons() async throws {
        let fake = try FakeRuntime("splash-chat-long-title", launcher: "stepped_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let conversation = Conversation(title: String(repeating: "A long title that goes on ", count: 4), messages: [
            ChatMessage(role: .user, text: "Hello"), ChatMessage(role: .assistant, text: "Hi."),
        ])
        try JSONEncoder().encode(conversation).write(to: fake.chats.appending(path: "\(conversation.id.uuidString).json"))
        let model = "example/A-Model-Whose-Name-Is-Long-Enough-To-Fill-The-Server-Button-GGUF:Q4"
        try fake.install(model)
        let state = fake.state()
        defer { state.quit() }
        await state.launch()
        for step in ["loaded", "warm"] { FileManager.default.createFile(atPath: fake.root.appending(path: step).path, contents: nil) }
        state.server.start(model, settings: ServeSettings(values: ["--port": String(fake.port)]))
        try await waitFor(state.server.phase == .ready, "ready")
        state.chats.selection = conversation.id
        state.section = .chat
        let window = await Snapshot.window(MainView().environment(state), size: CGSize(width: leastWindowWidth, height: 600), appearance: .aqua)
        defer { window.orderOut(nil) }
        /// Whether each toolbar item with a view is in the toolbar and inside the window.
        func shown() async throws -> [Bool] {
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(100))
                window.layoutIfNeeded()
                window.displayIfNeeded()
                pump(0.02)
            }
            return (window.toolbar?.items ?? []).compactMap { item in
                item.view.map { view in
                    item.isVisible && view.window === window && view.convert(view.bounds, to: nil).maxX <= window.frame.width
                }
            }
        }
        let withSidebar = try await shown()
        state.toggleSidebar()
        let withoutSidebar = try await shown()
        // The sidebar's button, the title and the terminal's; the Server's too while the sidebar,
        // which holds it, is hidden.
        #expect(withSidebar.count == 3 && withSidebar.allSatisfy { $0 }, "with the sidebar: \(withSidebar)")
        #expect(withoutSidebar.count == 4 && withoutSidebar.allSatisfy { $0 }, "without the sidebar: \(withoutSidebar)")
        // With the sidebar's columns gone, the title takes their room rather than staying as short as beside them.
        let picture = try #require(await Snapshot.picture(of: window))
        let scale = CGFloat(picture.pixelsHigh) / window.frame.height
        let ink = (Int(300 * scale)..<Int(520 * scale)).contains { x in
            (Int(16 * scale)..<Int(36 * scale)).contains { y in (picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 1) < 0.5 }
        }
        #expect(ink, "the title past 300 points")
    }
}

extension ChatScreenTests {
    /// The composer's text view, in `window`'s coordinates.
    static func field(in window: NSWindow) throws -> CGRect {
        let text = try #require(window.contentView?.firstTextView?.enclosingScrollView)
        return text.convert(text.bounds, to: nil)
    }

    static func clicksReachTheText(in window: NSWindow) throws -> Bool {
        let content = try #require(window.contentView), field = try field(in: window)
        let point = try #require(content.superview).convert(NSPoint(x: field.midX, y: field.midY), from: nil)
        return content.hitTest(point) === content.firstTextView
    }

    /// The frame before `change`, `count` drawn some 30 ms apart after it, and the one once still.
    static func frames(of window: NSWindow, count: Int = 8, _ change: () -> Void) async throws
        -> (before: NSBitmapImageRep, drawn: [NSBitmapImageRep], after: NSBitmapImageRep) {
        func picture() async throws -> NSBitmapImageRep { try #require(await Snapshot.picture(of: window)) }
        func bytes(_ picture: NSBitmapImageRep) -> Data { Data(bytes: picture.bitmapData!, count: picture.bytesPerRow * picture.pixelsHigh) }
        let before = try await picture()
        change()
        var drawn: [NSBitmapImageRep] = []
        for _ in 0..<count {
            pump(0.03)
            drawn.append(try await picture())
        }
        var after = try await picture()
        for _ in 0..<40 {
            pump(0.25)
            let next = try await picture()
            if bytes(next) == bytes(after) { break }
            after = next
        }
        return (before, drawn, after)
    }

    /// How faint the gray ink in `rect` is: the ratio of faint pixels to those at full strength, on a light ground.
    static func fading(_ picture: NSBitmapImageRep, _ rect: CGRect, _ window: NSWindow) -> Double {
        let scale = CGFloat(picture.pixelsHigh) / window.frame.height
        let color = colors(of: picture)
        var full = 0, faint = 0
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                let (r, g, b) = color(x, y)
                guard max(r, g, b) - min(r, g, b) < 0.08 else { continue }
                let lightness = (r + g + b) / 3
                if lightness < 0.6 { full += 1 } else if lightness < 0.9 { faint += 1 }
            }
        }
        return Double(faint) / Double(max(full, 1))
    }

    /// The color of each pixel of `picture`, by column and row from its top left, from 0 to 1 a component.
    static func colors(of picture: NSBitmapImageRep) -> (Int, Int) -> (Double, Double, Double) {
        let data = picture.bitmapData!, row = picture.bytesPerRow, size = picture.bitsPerPixel / 8
        let first = picture.bitmapFormat.contains(.alphaFirst) ? 1 : 0
        return { x, y in
            let at = y * row + x * size + first
            return (Double(data[at]) / 255, Double(data[at + 1]) / 255, Double(data[at + 2]) / 255)
        }
    }
}
