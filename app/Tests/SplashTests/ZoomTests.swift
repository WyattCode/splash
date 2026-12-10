import AppKit
import SwiftUI
import Testing
@testable import Splash

@MainActor @Suite(.serialized) struct ZoomTests {
    /// Zoom In and Zoom Out go a step at a time and stop at the ends; the size picked is kept for
    /// the next launch, and one that is no step's is taken as the actual size.
    @Test func theSizeStepsAndIsKept() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "splash-tests-\(UUID().uuidString)")
        defer {
            Zoom.shared.factor = 1
            try? FileManager.default.removeItem(at: folder)
        }
        let defaults = UserDefaults.kept(in: folder)
        let state = AppState.forTests(in: folder, defaults: defaults)
        #expect(state.zoom == 1 && state.smallerZoom == 0.9 && state.largerZoom == 1.1)
        while let larger = state.largerZoom { state.zoom = larger }
        #expect(state.zoom == 1.25 && state.smallerZoom == 1.1)
        Zoom.shared.factor = 1
        #expect(AppState.forTests(in: folder, defaults: defaults).zoom == 1.25)
        defaults.set(3, forKey: Preference.zoom)
        #expect(AppState.forTests(in: folder, defaults: defaults).zoom == 1)
    }

    /// A window open follows the size picked at once: its least width, the composer's text and
    /// the Chat's page.
    @Test func theOpenWindowFollowsTheSize() async throws {
        let (state, folder) = AppState.forTests()
        defer {
            Zoom.shared.factor = 1
            try? FileManager.default.removeItem(at: folder)
        }
        await state.launch()
        state.section = .chat
        let window = await Snapshot.window(MainView().environment(state), size: CGSize(width: 1070, height: 700),
                                           appearance: .aqua)
        defer { window.orderOut(nil) }
        func composer(in view: NSView) -> NSTextView? {
            (view as? NSTextView).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(composer).first
        }
        let content = try #require(window.contentView)
        for zoom in [1, 0.8, 1.25] {
            state.zoom = zoom
            try await waitFor(abs(window.contentMinSize.width - 1070 * zoom) < 1
                && content.frame.width >= window.contentMinSize.width
                && composer(in: content)?.font?.pointSize == zoomed(16))
            #expect(state.transcript.page.webView?.pageZoom == CGFloat(zoom))
        }
        // ⌘= takes it a step larger, as ⌘+ does.
        state.zoom = 1
        let key = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "=", charactersIgnoringModifiers: "=", isARepeat: false, keyCode: 24))
        #expect(window.performKeyEquivalent(with: key))
        try await waitFor(state.zoom == 1.1)
    }

    /// A size asked for shows its percentage over the window for a moment, at the end it can't
    /// pass too, where nothing else of the window changes.
    @Test func aSizeAskedForShowsForAMoment() async throws {
        let (state, folder) = AppState.forTests()
        defer {
            Zoom.shared.factor = 1
            try? FileManager.default.removeItem(at: folder)
        }
        await state.launch()
        let window = await Snapshot.window(MainView().environment(state), size: CGSize(width: 1200, height: 800),
                                           appearance: .aqua)
        defer { window.orderOut(nil) }
        // The part the percentage shows over: nothing drawn elsewhere counts.
        func picture() async throws -> Data {
            let whole = try #require(await Snapshot.picture(of: window)?.cgImage)
            let scale = CGFloat(whole.width) / window.frame.width
            let part = CGRect(x: (window.frame.width - 300) * scale, y: toolbarHeight * scale, width: 300 * scale, height: 70 * scale)
            let cropped = try #require(whole.cropping(to: part))
            return try #require(NSBitmapImageRep(cgImage: cropped).tiffRepresentation)
        }
        try await Task.sleep(for: .seconds(1))
        let before = try await picture()
        state.zoomToActualSize()
        try await Task.sleep(for: .seconds(1))
        let during = try await picture()
        #expect(during != before, "no percentage showed")
        try await Task.sleep(for: ZoomBadge.stays)
        let after = try await picture()
        #expect(after == before, "the percentage stayed")
    }

    /// The menu's commands and the percentage's buttons step the size, and ask for it to show at
    /// an end it can't pass too.
    @Test func eachCommandAsksForTheSizeToShow() {
        let (state, folder) = AppState.forTests()
        defer {
            Zoom.shared.factor = 1
            try? FileManager.default.removeItem(at: folder)
        }
        let asked = Zoom.shared.asked
        state.zoomIn()
        #expect(state.zoom == 1.1)
        state.zoomOut()
        state.zoomOut()
        #expect(state.zoom == 0.9)
        state.zoomToActualSize()
        #expect(state.zoom == 1)
        for _ in 0..<3 { state.zoomOut() }
        #expect(state.zoom == 0.8 && Zoom.shared.asked == asked + 7)
    }

    /// The window's least size is the design's at the size picked, and no more than its screen has
    /// room for.
    @Test func theLeastSizeFitsTheScreen() {
        defer { Zoom.shared.factor = 1 }
        Zoom.shared.factor = 1.25
        #expect(leastWindowSize(on: nil) == CGSize(width: 1337.5, height: 750))
        #expect(leastWindowSize(on: CGSize(width: 1920, height: 1050)) == CGSize(width: 1337.5, height: 750))
        #expect(leastWindowSize(on: CGSize(width: 1280, height: 775)) == CGSize(width: 1280, height: 723))
    }

    /// A log followed at its end stays there as its text grows.
    @Test func aLogStaysAtItsEndAsItsTextGrows() async throws {
        defer { Zoom.shared.factor = 1 }
        let log = LogScrollView()
        log.frame = NSRect(x: 0, y: 0, width: 700, height: 200)
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 700, height: 200), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = log
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        log.text.string = (1...300).map { "line \($0)" }.joined(separator: "\n")
        log.text.font = LogScrollView.font
        log.layoutSubtreeIfNeeded()
        log.text.sizeToFit()
        log.text.scrollToEndOfDocument(nil)
        var below: CGFloat { log.text.frame.height - log.contentView.bounds.maxY }
        try await waitFor(below < 1)
        for zoom in [1.25, 0.8] {
            Zoom.shared.factor = zoom
            log.fit()
            try await Task.sleep(for: .seconds(0.3))
            #expect(below < 1, "\(below) points below the view at \(zoom)")
        }
    }
}
