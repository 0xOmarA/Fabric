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
    /// The first five columns (Time, App, Account, Action, Conversation), each holding its usual words in 13 pt; Result
    /// takes the remaining width (N28L-23: at 100, 88, 128, 104 and 92 in 15 pt the time lost its year and time of day,
    /// Action and a refusal's reason were cut).
    package static let columns: [CGFloat] = [140, 80, 120, 108, 84]
    /// The column naming the account, a Matrix ID.
    package static let accountColumn = 2
    /// The column naming the row's place (Conversation), which opens it.
    package static let placeColumn = 4
    /// The space between two columns.
    package static let columnGap: CGFloat = 8

    /// Result's width in a table `width` wide: what the shown fixed columns and their gaps leave.
    package static func resultWidth(in width: CGFloat, showingAccount: Bool) -> CGFloat {
        let shown = columns.indices.filter { showingAccount || $0 != accountColumn }
        return width - shown.map { columns[$0] }.reduce(0, +) - CGFloat(shown.count) * columnGap
    }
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
    /// Whether the Account column shows: a table whose rows all name one account leaves it out, since it would repeat
    /// the same Matrix ID down every row; VoiceOver still reads it.
    private let showsAccount: Bool

    /// A fixed column layout with a scrolling body and caller-supplied data and actions.
    package init(
        headings: [String], rows: [Row], rule: Color, hasMore: Bool, values: @escaping (Row) -> [String]?, accessibleRow: @escaping (Row) -> String,
        open: @escaping (Row) -> (() -> Void)? = { _ in nil }, openTitle: String = "", showsAccount: Bool = true,
        @ViewBuilder cell: @escaping (String, FormActivityCell) -> Cell, @ViewBuilder reset: () -> Reset, @ViewBuilder more: () -> More
    ) {
        self.open = open
        self.openTitle = openTitle
        self.showsAccount = showsAccount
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

    /// Every fixed column keeps to one line, so a Matrix ID or an app's name never makes its row two lines high (V1N-4:
    /// a Matrix ID broke mid-word and an app's name wrapped): what does not fit ends in "…", in the middle for the
    /// Account column's Matrix ID so its server stays readable, and the whole text shows on hover. Result takes the
    /// remainder and wraps at its words, so a refusal's reason, what the log is opened for, is read whole (N28L-23).
    /// VoiceOver reads the whole row.
    private func cells(_ texts: [String], heading: Bool, open: (() -> Void)? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: FormActivityTableLayout.columnGap) {
            ForEach(texts.indices.filter { showsAccount || $0 != FormActivityTableLayout.accountColumn }, id: \.self) { index in
                let columns = FormActivityTableLayout.columns
                let width = columns.indices.contains(index) ? columns[index] : nil
                Group {
                    if let open, index == FormActivityTableLayout.placeColumn {
                        Button(action: open) { cell(texts[index], .link) }.buttonStyle(.plain).help(openTitle)
                    } else {
                        cell(texts[index], heading ? .heading : .value).help(heading ? "" : texts[index])
                    }
                }
                    .lineLimit(width == nil ? nil : 1)
                    .truncationMode(index == FormActivityTableLayout.accountColumn ? .middle : .tail)
                    .fixedSize(horizontal: false, vertical: width == nil)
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
        /// The space above and below body text.
        static var rowInset: CGFloat { 6 }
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
