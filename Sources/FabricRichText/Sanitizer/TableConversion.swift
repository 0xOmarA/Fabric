/// Conversion of a `table` element into a table block.
///
/// Rows in `thead` are header rows; rows in `tbody`, `tfoot` or directly in the table are body rows; the first
/// `caption` is the caption. Anything else inside the table (text, stray elements, content between cells)
/// is moved in front of the table, as HTML's foster parenting does, so no text is lost. A table without rows
/// or caption leaves only that moved content.
enum TableConversion {
    /// The flow of `table`, converting nested nodes with `convert`.
    static func flow(of table: HTMLElement, convert: ([HTMLNode]) -> [FlowItem]) -> [FlowItem] {
        var collector = Collector()
        for node in table.children {
            collector.add(node, section: .body, convert: convert)
        }
        guard collector.hasContent else {
            return collector.fostered
        }
        let block = RichTable(caption: collector.caption, header: collector.header, body: collector.body)
        return collector.fostered + [.block(.table(block))]
    }

    /// The parts of one table found so far.
    private struct Collector {
        /// The caption.
        var caption = TableCaption.absent
        /// Header rows.
        var header: [RichTableRow] = []
        /// Body rows.
        var body: [RichTableRow] = []
        /// Content moved in front of the table.
        var fostered: [FlowItem] = []

        /// Whether the table has a caption or a row.
        var hasContent: Bool {
            !header.isEmpty || !body.isEmpty || caption != .absent
        }

        /// Adds a child of the table or of a row group in `section`.
        mutating func add(_ node: HTMLNode, section: RowSection, convert: ([HTMLNode]) -> [FlowItem]) {
            guard case .element(let element) = node else {
                foster([node], convert: convert)
                return
            }
            switch element.kind {
            case .caption where caption == .absent:
                caption = .present(Flow.inlines(convert(element.children)))
            case .tableSection(let kind):
                for child in element.children {
                    add(child, section: kind == .head ? .head : .body, convert: convert)
                }
            case .tableRow:
                let row = self.row(element, convert: convert)
                switch section {
                case .head: header.append(row)
                case .body: body.append(row)
                }
            case .anchor, .styled, .paragraph, .heading, .blockquote, .unorderedList, .orderedList, .listItem, .rule,
                .lineBreak, .division, .span, .font, .image, .preformatted, .table, .tableCell, .caption, .details,
                .summary, .replyFallback, .document, .dropped, .otherVoid, .other:
                foster([node], convert: convert)
            }
        }

        /// The cells of a `tr`; other content in the row is fostered.
        private mutating func row(_ element: HTMLElement, convert: ([HTMLNode]) -> [FlowItem]) -> RichTableRow {
            let cells = element.children.compactMap { node -> RichTableCell? in
                guard case .element(let cell) = node, case .tableCell(let role) = cell.kind else {
                    foster([node], convert: convert)
                    return nil
                }
                return RichTableCell(role: role, content: Flow.blocks(convert(cell.children)))
            }
            return RichTableRow(cells: cells)
        }

        /// Moves the visible content of `nodes` in front of the table; whitespace between table parts is
        /// dropped.
        private mutating func foster(_ nodes: [HTMLNode], convert: ([HTMLNode]) -> [FlowItem]) {
            let items = convert(nodes)
            let blocks = Flow.blocks(items)
            fostered.append(contentsOf: blocks.map(FlowItem.block))
        }
    }

    /// Which rows a row group holds.
    private enum RowSection {
        /// `thead`.
        case head
        /// `tbody`, `tfoot` or the table itself.
        case body
    }
}
