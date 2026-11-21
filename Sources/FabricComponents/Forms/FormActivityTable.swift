package import SwiftUI

/// The measured activity table, with its headings and current page above the supplied pagination action.
package struct FormActivityTable<Entry: Identifiable, Header: View, Row: View, Footer: View>: View {
    /// The page, newest first.
    let entries: [Entry]
    /// The separator colour for the current appearance.
    let rule: Color
    /// Whether the visible page has older entries.
    let showsFooter: Bool
    /// The supplied text for the six column headings.
    let header: Header
    /// The text and spoken label for an entry.
    let row: (Entry) -> Row
    /// The next page's action and its status.
    let footer: Footer

    /// Arranges the visible entries and the current page's footer.
    package init(
        entries: [Entry], rule: Color, showsFooter: Bool, @ViewBuilder header: () -> Header, @ViewBuilder row: @escaping (Entry) -> Row,
        @ViewBuilder footer: () -> Footer
    ) {
        self.entries = entries
        self.rule = rule
        self.showsFooter = showsFooter
        self.header = header()
        self.row = row
        self.footer = footer()
    }

    /// Keeps the headings above the scrolling rows and exposes each loaded row to accessibility.
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.bottom, 6)
            separator
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { entry in
                        row(entry).padding(.vertical, 6)
                        separator
                    }
                    if showsFooter {
                        VStack(alignment: .leading, spacing: 8) { footer }.padding(.vertical, 10)
                    }
                }
            }
            .frame(maxHeight: 340)
        }
    }

    /// A hairline between table rows.
    private var separator: some View {
        Rectangle().fill(rule).frame(height: 1)
    }
}

/// One line of the activity table, with the same track widths for headers and entries.
package struct FormActivityCells<Cell: View>: View {
    /// Time, App, Account, Action and Conversation; Result takes the remaining width.
    private let widths: [CGFloat] = [100, 88, 128, 104, 92]
    /// The text values in reading order.
    let texts: [String]
    /// Applies the caller's text component and style.
    let cell: (String) -> Cell

    /// Fits the supplied cells to the table's six columns.
    package init(texts: [String], @ViewBuilder cell: @escaping (String) -> Cell) {
        self.texts = texts
        self.cell = cell
    }

    /// Binds the text width to the column width and wraps at most two lines.
    package var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ForEach(Array(texts.enumerated()), id: \.offset) { index, text in
                let fixedWidth = widths.indices.contains(index) ? widths[index] : nil
                cell(text).lineLimit(2)
                    .frame(width: fixedWidth, alignment: .leading)
                    .frame(maxWidth: fixedWidth == nil ? .infinity : nil, alignment: .leading)
            }
        }
    }
}
