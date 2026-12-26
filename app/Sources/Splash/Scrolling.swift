import AppKit
import SwiftUI

@MainActor final class PageEnd {
    weak var view: NSView?
}

extension EnvironmentValues {
    @Entry var pageEnd: PageEnd?
}

/// SwiftUI content in an AppKit scroll view, for responsive scrolling; no environment or `animation` reaches it from outside.
struct AppKitScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { proxy in
            Scroller(bottom: proxy.safeAreaInsets.bottom, content: content)
                .ignoresSafeArea(edges: .bottom)
        }
    }
}

private struct Scroller<Content: View>: NSViewRepresentable {
    /// The safe area's height at the bottom.
    let bottom: CGFloat
    let content: Content

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = FocusScroll()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.horizontalScrollElasticity = .none
        scroll.automaticallyAdjustsContentInsets = false
        let document = Document(rootView: Measured(content: content, coordinator: context.coordinator))
        document.sizingOptions = []
        document.autoresizingMask = [.width]
        document.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: 1)
        scroll.documentView = document
        context.coordinator.scroll = scroll
        context.coordinator.inset(bottom)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? Document)?.rootView = Measured(content: content, coordinator: context.coordinator)
        context.coordinator.inset(bottom)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Keeps what has the keyboard in view: SwiftUI's focus scrolls only its own scroll views.
    final class FocusScroll: NSScrollView {
        private var watch: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watch = window?.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
                MainActor.assumeIsolated { self?.reveal(window.firstResponder) }
            }
        }

        private func reveal(_ responder: NSResponder?) {
            guard let document = documentView, var view = responder as? NSView, view !== document,
                  view.isDescendant(of: document) else { return }
            // A text field's editor stands in for the field.
            if let editor = view as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView { view = field }
            document.scrollToVisible(view.convert(view.bounds, to: document).insetBy(dx: 0, dy: -Grouped.rowPadding))
        }
    }

    /// A hosting view takes scroll-wheel events, which bars responsive scrolling unless it opts in.
    final class Document: NSHostingView<Measured> {
        override class var isCompatibleWithResponsiveScrolling: Bool { true }
    }

    /// Takes the document's height whatever the content's, as a hosting view centers a root view of another height.
    struct Measured: View {
        let content: Content
        let coordinator: Coordinator

        var body: some View {
            content
                .environment(\.pageEnd, coordinator.pageEnd)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { coordinator.measured($0) }
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var scroll: NSScrollView?
        let pageEnd = PageEnd()
        /// The scroll to the content's new end under way (`measured`): from where, to where, the
        /// content's height, when it began, and where it put the clip last, to tell the reader's
        /// scrolling.
        private var glide: (from: CGFloat, to: CGFloat, height: CGFloat, began: CFTimeInterval, placed: CGFloat?, foot: CGFloat?)?
        private var link: CADisplayLink?

        /// Makes the document as tall as its content; where that would clamp the scroll, `drew` glides there.
        func measured(_ height: CGFloat) {
            guard let scroll, let document = scroll.documentView else { return }
            let size = NSSize(width: scroll.contentView.bounds.width, height: max(1, height.rounded(.up)))
            // The height the document has already, mid-scroll to a shorter one: that scroll ends.
            guard document.frame.size != size else { return stop() }
            let clip = scroll.contentView
            let end = max(size.height - clip.bounds.height + scroll.contentInsets.bottom, -scroll.contentInsets.top)
            if !Motion.reduced, size.width == document.frame.width, clip.bounds.minY > end + 0.5 {
                stop()
                let at = pageEnd.view.map { $0.convert($0.bounds, to: document).maxY }
                glide = (clip.bounds.minY, end, size.height, CACurrentMediaTime(), nil, at)
                // SwiftUI can move the host of the marker or an ancestor while its own
                // frame is unchanged. Follow those moves before the frame is displayed.
                var ancestor = pageEnd.view?.superview
                while let foot = ancestor, foot !== document {
                    ancestor = foot.superview
                    foot.postsFrameChangedNotifications = true
                    NotificationCenter.default.addObserver(self, selector: #selector(moved(_:)),
                                                           name: NSView.frameDidChangeNotification, object: foot)
                }
                link = scroll.displayLink(target: self, selector: #selector(step))
                link?.add(to: .main, forMode: .common)
                return
            }
            stop()
            document.setFrameSize(size)
        }

        // Move the clip in the same frame as the row, without waiting for the next refresh.
        @objc private func moved(_ notification: Notification) {
            if let link { step(link) }
        }

        @objc private func step(_ link: CADisplayLink) {
            guard let scroll, let document = scroll.documentView, let glide else { return stop() }
            let clip = scroll.contentView
            // Scrolled by the reader since: the content takes its height, as far as it goes.
            if let placed = glide.placed, abs(clip.bounds.minY - placed) > 0.5 {
                document.setFrameSize(NSSize(width: document.frame.width, height: glide.height))
                return stop()
            }
            // Follow the bottom row as SwiftUI actually draws it. The layout can change
            // several frames before that row starts moving. Other pages use the spring.
            let time = max(0, link.timestamp - glide.began)
            let done = time >= Motion.settleSeconds * 2
            let y: CGFloat
            if done {
                y = glide.to
            } else if let foot = pageEnd.view, let start = glide.foot, foot.isDescendant(of: document) {
                let at = foot.convert(foot.bounds, to: document).maxY
                y = max(glide.to, min(glide.from, glide.from + at - start))
            } else {
                y = glide.from + (glide.to - glide.from) * Motion.settleSpring.value(target: 1.0, time: time)
            }
            // The document keeps room for the clip until the scroll ends.
            let visible = clip.bounds.height - scroll.contentInsets.bottom
            document.setFrameSize(NSSize(width: document.frame.width, height: done ? glide.height : max(glide.height, (y + visible).rounded(.up))))
            clip.setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y))
            scroll.reflectScrolledClipView(clip)
            self.glide?.placed = clip.bounds.minY
            if done { stop() }
        }

        private func stop() {
            NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
            link?.invalidate()
            link = nil
            glide = nil
        }

        /// Ends the content `bottom` above the scroll view's bottom edge.
        func inset(_ bottom: CGFloat) {
            guard let scroll, scroll.contentInsets.bottom != bottom else { return }
            scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: bottom, right: 0)
        }
    }
}
