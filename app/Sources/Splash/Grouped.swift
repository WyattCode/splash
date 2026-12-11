import SwiftUI

/// The measures of a page of grouped cards, as a grouped form keeps them.
enum Grouped {
    /// Around the cards, in the column.
    @MainActor static var margin: CGFloat { zoomed(26) }
    /// Between one section's end and the next one's header.
    @MainActor static var spacing: CGFloat { zoomed(30) }
    /// From a card's edges to its rows' content and separators, and its header's and footer's.
    @MainActor static var inset: CGFloat { zoomed(18) }
    /// Above and below a row's content.
    @MainActor static var rowPadding: CGFloat { zoomed(16) }
    /// The line of a row's labeled control: a control taller than its label reaches into the row's
    /// padding.
    @MainActor static var line: CGFloat { zoomed(24) }
    @MainActor static var corner: CGFloat { zoomed(16) }
}

/// A page of sections of rows in cards, as a grouped form draws them, laid out whole, once, in a
/// scroll view of AppKit's (`AppKitScroll`). A form builds the rows that come into view as it
/// scrolls, and estimates the height of those it hasn't built: a scroll then works through much of
/// each frame, and the content moves as an estimate comes true.
///
/// Its labeled controls and toggles lay out as a grouped form lays them out. The sections are a
/// SwiftUI hierarchy of their own, with the app's state: what they show and how it animates is up to
/// them, as a view of their own. The page ends at the toolbar, under its line.
struct GroupedPage<Content: View>: View {
    /// The column's width, the cards inset in it.
    let column: CGFloat
    @ViewBuilder let content: Content

    @Environment(AppState.self) private var state

    var body: some View {
        AppKitScroll {
            VStack(alignment: .leading, spacing: Grouped.spacing) { content }
                .padding(Grouped.margin)
                .frame(maxWidth: column)
                .labeledContentStyle(GroupedLabeledContent())
                .toggleStyle(GroupedSwitch())
                .environment(state)
        }
        .toolbarLine()
    }
}

/// A section of a `GroupedPage`: its header, its rows in a card, a line between each two, and its
/// footer; nothing where all of them are empty.
struct GroupedSection<Content: View, Header: View, Footer: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let header: Header
    @ViewBuilder let footer: Footer

    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header, @ViewBuilder footer: () -> Footer) {
        self.content = content()
        self.header = header()
        self.footer = footer()
    }

    var body: some View {
        // A view of its own, so that a transition the page gives the section stays the section's: given
        // to the rows' groups, it reached each row, over the row's own, and the requests a disclosure
        // opens faded in a quarter of a second after their card had grown.
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: content) { rows in
                Group(subviews: header) { headers in
                    Group(subviews: footer) { footers in
                        // Its parts come and go as its rows do (`Motion.comingAndGoing`): a card that
                        // came with its first row, as a download's under the first run's welcome, faded
                        // in with it over the rows still moving down to make room for it, and a footer
                        // that went faded out over the rows moving up into its place.
                        if !rows.isEmpty || !headers.isEmpty || !footers.isEmpty {
                            VStack(alignment: .leading, spacing: 0) {
                                if !headers.isEmpty {
                                    VStack(alignment: .leading, spacing: 0) { ForEach(headers) { $0 } }
                                        .padding(.horizontal, Grouped.inset)
                                        .padding(.bottom, Grouped.inset)
                                        .transition(Motion.comingAndGoing)
                                }
                                if !rows.isEmpty {
                                    card(rows)
                                        .transition(Motion.comingAndGoing)
                                }
                                if !footers.isEmpty {
                                    VStack(alignment: .leading, spacing: 0) { ForEach(footers) { $0 } }
                                        .font(.appSubheadline)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, Grouped.inset)
                                        .padding(.vertical, Grouped.inset)
                                        .transition(Motion.comingAndGoing)
                                }
                            }
                            .transition(Motion.comingAndGoing)
                        }
                    }
                }
            }
        }
    }

    private func card(_ rows: SubviewsCollection) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in cardRow(row, ruled: row.id != rows.first?.id) }
        }
        // A grouped form's card, a shade off the window in either appearance.
        .background(Color(nsColor: .quaternarySystemFill), in: .rect(cornerRadius: Grouped.corner))
        // Its rows within it as it grows and shrinks.
        .clipShape(.rect(cornerRadius: Grouped.corner))
    }
}

/// A row of a card, `ruled` off from the row above it by a line that moves with it; a `Fold`, whose
/// rows rule themselves, as it is.
@MainActor @ViewBuilder private func cardRow(_ row: Subview, ruled: Bool) -> some View {
    let fold = row.containerValues.fold
    Group {
        if fold {
            row
        } else {
            if ruled {
                Rectangle()
                    .fill(.quaternary.opacity(0.5))
                    .frame(height: 1)
                    .padding(.horizontal, Grouped.inset)
            }
            row
                .padding(.horizontal, Grouped.inset)
                .padding(.vertical, Grouped.rowPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    .transition(fold ? (row.containerValues.pushes ? Motion.unfolding : Motion.revealed) : Motion.comingAndGoing)
}

/// The rows of a card that a disclosure folds and unfolds, as one block, never the card's first:
/// uncovered from the top as what follows moves down, and covered as it moves up (`Motion.unfolding`),
/// so that neither is drawn over the other. Within it, rows come and go as a card's do.
struct Fold<Content: View>: View {
    /// Whether what stays in the card moves down under these rows as they unfold: they are then
    /// uncovered on their own (`Motion.unfolding`), else with the card's foot (`Motion.revealed`).
    var pushes = true
    @ViewBuilder let content: Content

    var body: some View {
        // A stack outside the rows' group, so that the card takes them as one row.
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in cardRow(row, ruled: true) }
            }
        }
        .containerValue(\.fold, true)
        .containerValue(\.pushes, pushes)
    }
}

extension GroupedSection where Footer == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) {
        self.init(content: content, header: header) { EmptyView() }
    }
}

extension GroupedSection where Header == EmptyView, Footer == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(content: content, header: { EmptyView() }) { EmptyView() }
    }
}

extension ContainerValues {
    /// Whether a row of a card is a `Fold`.
    @Entry var fold = false
    /// `Fold.pushes`.
    @Entry var pushes = true
}

/// A labeled control as a grouped form lays one out: the label at the row's start, the control at its
/// end in a control's line (`Grouped.line`), their first lines of text on one line.
struct GroupedLabeledContent: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline) {
            configuration.label
            Spacer(minLength: zoomed(16))
            // Moving with its row as one (`geometryGroup`): a button's title, redrawn as it was
            // enabled, as the suggestions' Download buttons are as a first download ends, left its
            // bezel for where the row ends up as the row moved down.
            configuration.content.frame(height: Grouped.line).geometryGroup()
        }
    }
}

/// A toggle as a grouped form shows one: its label at the row's start, a mini switch at its end.
struct GroupedSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: zoomed(16))
            Toggle("", isOn: configuration.$isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                // In a control's line, as a labeled control's is, not at the height the switch of
                // AppKit's gives: switches coming in with Advanced, asked theirs as they were
                // made, laid the card out a row short for the frame after the click, the
                // sections under it jumping up by as much.
                .frame(height: Grouped.line)
        }
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}
