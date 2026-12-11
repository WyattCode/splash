import AppKit
import SwiftUI

/// The app's motion, in three meanings, and the one place SwiftUI's durations and curves are named
/// (their twins keep the same values: AppKit's, in a popup's fade, and the transcript page's
/// `--quick`, `--settle` and glide to the latest message):
/// - `quick`, touch and feedback: a field's ring, a check, the mark's color, a reply's actions
///   coming into view; a SwiftUI hover highlight comes at once, the page's within `quick`;
/// - `settle`, a change of state or shape: a disclosure, rows and sections coming and going, the
///   server's stage across the window, the drawer switch's pill, figures that change, the sidebar and the
///   drawer sliding away and back;
/// - `glide`, travel: a scroll to the latest message, the mark taking its pose as a model becomes
///   ready. The scroll to options opened goes with their unfolding, on `settle` (`ScrollTarget`).
///
/// What appears fades in within `settle`, a section or a row of a page once what makes room for it
/// has moved, and what goes from a page goes at once (`comingAndGoing`), but for what a disclosure
/// folds and the running model's figures, which are uncovered and covered as what follows moves
/// (`unfolding`); what the composer holds comes and goes at once (`Composer`); a row's words change in
/// place, and one check shows at a time. Nothing slides in but the drawer switch's pill, the sidebar
/// and the drawer.
/// While a reply streams, the page lets its text out over the frames that follow it
/// and eases toward the bottom after it, so that its lines slide in (page.js, `paced` and
/// `follower`); nothing else loops then, as drawing shares the GPU with the model: the reply's
/// counters change once a second without rolling, and the engine's figures, every 2 s, change in
/// place. The swap of the Server and the Chat, the composer's height, a popup's opening and the
/// Server's card, whose words and buttons change at once, don't move. With Reduce Motion
/// changes of state and travel happen at once, streaming text shows as it comes and the page
/// follows it at once, and the mark keeps its pose.
@MainActor
enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let quick = Animation.easeOut(duration: 0.12)
    static var settle: Animation? { reduced ? nil : .spring(settleSpring) }
    static var glide: Animation? { reduced ? nil : .smooth(duration: 0.4) }
    static let settleSeconds = 0.24
    /// `settle`'s curve, which a page's scroll follows in step with its content (`AppKitScroll`).
    static let settleSpring = Spring.smooth(duration: settleSeconds)

    /// How a section or a row of a page comes and goes as the state changes: one that goes, goes
    /// at once, and one that comes fades in within `settle` once what makes room for it has moved,
    /// so that nothing fades over what moves; in a switch of models a row faded out over the rows
    /// moving into its place, and one faded in over those still moving away. One that goes is
    /// hidden at once, unanimated: left as it was (`identity`), it stayed drawn where it was until
    /// the change's animations ended, as the suggestion downloaded first on the first run did,
    /// over the rows moving into its place and the download's row fading in there.
    static var comingAndGoing: AnyTransition {
        .asymmetric(insertion: .opacity.animation(settle?.delay(settleSeconds)), removal: .opacity.animation(nil))
    }

    /// How what a disclosure folds (`Fold`) and the running model's figures come and go: laid out
    /// whole, uncovered from its top on `settle` as what follows moves down by as much, and covered as
    /// it moves up. Held back until the card had grown (`comingAndGoing`), the card stood empty for a
    /// quarter of a second; faded in or out where it was, it was drawn over the rows still moving.
    static var unfolding: AnyTransition {
        .modifier(active: Uncovered(part: 0), identity: Uncovered(part: 1)).animation(settle)
    }

    /// How what a disclosure folds comes and goes with nothing under it moving but the card's foot,
    /// which uncovers and covers it: there whole at once, and gone once the foot has covered it.
    static var revealed: AnyTransition {
        .asymmetric(insertion: .identity,
                    removal: .opacity.animation(reduced ? nil : .linear(duration: 0.01).delay(settleSeconds)))
    }
}

/// The top `part` of a view, the rest clipped.
private struct Uncovered: ViewModifier, @preconcurrency Animatable {
    var part: CGFloat

    var animatableData: CGFloat {
        get { part }
        set { part = newValue }
    }

    func body(content: Content) -> some View {
        content.clipShape(Top(part: part))
    }

    private struct Top: Shape {
        let part: CGFloat

        func path(in rect: CGRect) -> Path {
            Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height * part))
        }
    }
}
