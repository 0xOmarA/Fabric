package import SwiftUI

/// Reserves one activity-table placement while its first page is read and after it arrives.
package struct FormActivityViewport<Content: View>: View {
    /// The current table, empty state or refusal.
    private let content: Content

    /// Uses the same fitted sheet footprint for each state of the activity table.
    package init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    /// Lets the table scroll under its heading within the reserved region.
    package var body: some View {
        VStack(alignment: .leading, spacing: FormActivityTableLayout.noticeGap) {
            content
        }
        .frame(height: FormActivityTableLayout.reservedHeight, alignment: .topLeading)
    }
}

/// The activity area's shared measure in DESIGN §3.24.13.
nonisolated package enum FormActivityTableLayout {
    /// The most height the table gives to rows and pagination.
    package static let bodyHeight: CGFloat = 340
    /// The heading and rule above the scrolling rows.
    private static let headerHeight: CGFloat = 27
    /// The space reserved before and after results arrive.
    package static let reservedHeight = bodyHeight + headerHeight
    /// The space before the scoped status or refusal.
    fileprivate static let noticeGap: CGFloat = 12
}

/// What a cell of the activity table is, for the caller's typography: a column heading, a value, or a value that opens
/// the row's place (Conversation, when the row has one), drawn as a link (C-279: it read like the plain words beside it).
package enum FormActivityCell: Sendable, Hashable {
    /// A column heading.
    case heading
    /// A value.
    case value
    /// A value that opens the row's place.
    case link
}

/// The table in the agent activity sheet keeps its headings visible and scrolls only its activity rows.
package struct FormActivityTable<Row: Identifiable, Cell: View, Reset: View, More: View>: View {
    /// The six display names of the columns.
    private let headings: [String]
    /// The current result page.
    private let rows: [Row]
    /// The hairline below the header and each row.
    private let rule: Color
    /// The visible column values, absent for a reset row.
    private let values: (Row) -> [String]?
    /// A single spoken description of an activity row.
    private let accessibleRow: (Row) -> String
    /// Typesets each table cell, with the role chosen by the caller.
    private let cell: (String, FormActivityCell) -> Cell
    /// The copy of the history reset note.
    private let reset: Reset
    /// Whether there is another page to show.
    private let hasMore: Bool
    /// Shows the action after the current page if another page is available.
    private let more: More
    /// What opens a row's place (Show in Conversation), when the row has one.
    private let open: (Row) -> (() -> Void)?
    /// The open action's name, for its menu item, help and VoiceOver.
    private let openTitle: String

    /// A fixed column layout with a scrolling body and caller-supplied data and actions.
    package init(
        headings: [String], rows: [Row], rule: Color, hasMore: Bool, values: @escaping (Row) -> [String]?, accessibleRow: @escaping (Row) -> String,
        open: @escaping (Row) -> (() -> Void)? = { _ in nil }, openTitle: String = "",
        @ViewBuilder cell: @escaping (String, FormActivityCell) -> Cell, @ViewBuilder reset: () -> Reset, @ViewBuilder more: () -> More
    ) {
        self.open = open
        self.openTitle = openTitle
        self.headings = headings
        self.rows = rows
        self.rule = rule
        self.hasMore = hasMore
        self.values = values
        self.accessibleRow = accessibleRow
        self.cell = cell
        self.reset = reset()
        self.more = more()
    }

    /// Keeps every row accessible even when the current page exceeds the viewport.
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cells(headings, heading: true)
                .padding(.bottom, Metrics.rowInset)
                .accessibilityHidden(true)
            divider
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        entry(row)
                        divider
                    }
                    if hasMore {
                        more.padding(.vertical, Metrics.moreInset)
                    }
                }
            }
            .frame(maxHeight: FormActivityTableLayout.bodyHeight)
        }
    }

    /// The row is read as one element so each value can be announced with its heading; a row with a place offers its
    /// open action on the place's column, in its menu and to VoiceOver (DESIGN 3.24.13).
    private func entry(_ row: Row) -> some View {
        let open = self.open(row)
        return Group {
            if let texts = values(row) {
                cells(texts, heading: false, open: open)
            } else {
                reset.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, Metrics.rowInset)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibleRow(row))
        .modifier(FormActivityRowOpen(title: openTitle, open: open))
    }

    /// Every cell keeps to one line, so a row is one line high whatever it holds (V1N-4: a Matrix ID broke mid-word
    /// and an app's name wrapped, two lines a row): what does not fit ends in "…", in the middle for the Account column's
    /// Matrix ID so its server stays readable, and the whole text shows on hover; VoiceOver reads the whole row.
    /// Result uses the remainder.
    private func cells(_ texts: [String], heading: Bool, open: (() -> Void)? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.columnGap) {
            ForEach(texts.indices, id: \.self) { index in
                let width = Metrics.columns.indices.contains(index) ? Metrics.columns[index] : nil
                Group {
                    if let open, index == Metrics.placeColumn {
                        Button(action: open) { cell(texts[index], .link) }.buttonStyle(.plain).help(openTitle)
                    } else {
                        cell(texts[index], heading ? .heading : .value).help(heading ? "" : texts[index])
                    }
                }
                    .lineLimit(1)
                    .truncationMode(index == Metrics.accountColumn ? .middle : .tail)
                    .frame(width: width, alignment: .leading)
                    .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            }
        }
    }

    /// A thin visual rule between rows.
    private var divider: some View {
        Rectangle().fill(rule).frame(height: Metrics.ruleWidth).accessibilityHidden(true)
    }

    /// The table placement in DESIGN 3.24.13.
    private enum Metrics {
        /// The first five columns, with the result in the remaining width.
        static var columns: [CGFloat] { [100, 88, 128, 104, 92] }
        /// The column naming the account, a Matrix ID.
        static var accountColumn: Int { 2 }
        /// The column naming the row's place (Conversation), which opens it.
        static var placeColumn: Int { 4 }
        /// The space above and below body text.
        static var rowInset: CGFloat { 6 }
        /// The space between two columns.
        static var columnGap: CGFloat { 8 }
        /// The thickness of a row's separator.
        static var ruleWidth: CGFloat { 1 }
        /// The space between the last row and the pagination button.
        static var moreInset: CGFloat { 10 }
    }
}

/// A row's open action in its context menu and as a VoiceOver action; nothing for a row without a place.
private struct FormActivityRowOpen: ViewModifier {
    /// The action's name.
    let title: String
    /// What opens the row's place.
    let open: (() -> Void)?

    /// The row with its open action, when it has one.
    func body(content: Content) -> some View {
        if let open {
            content
                .contextMenu { Button(title, action: open) }
                .accessibilityAction(named: Text(title), open)
        } else {
            content
        }
    }
}
