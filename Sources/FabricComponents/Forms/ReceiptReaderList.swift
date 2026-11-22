package import AppKit

/// The Seen By sheet's native table, documented size and measured reader rows.
package enum ReceiptReaderList {
    /// The reader sheet's measured width.
    package static let sheetWidth: CGFloat = 440
    /// The reader list's height in a sheet with enough room.
    private static let preferredHeight: CGFloat = 360
    /// The gap between the caption, readers and the inline status and between its actions.
    package static let spacing: CGFloat = 12
    /// The narrowest space that safely fits either native scroller style.
    package static let scrollerWidth = max(
        NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy),
        NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay))
    /// The measurement used for each reader's picture, title and time.
    package static var rowVariant: CompactListRowVariant { .receipt(scroller: scrollerWidth) }

    /// A native list with one column, whose data source and actions are supplied by the host.
    package static func table(label: String) -> ReceiptReaderTable {
        let table = ReceiptReaderTable(frame: .zero)
        table.headerView = nil
        table.rowHeight = rowVariant.height
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("reader")))
        table.setAccessibilityLabel(label)
        return table
    }

    /// The ordinary form viewport with the native reader table as its scrolling document.
    package static func viewport(for table: ReceiptReaderTable) -> AppKitFormViewport {
        AppKitFormViewport(table: table, preferredHeight: preferredHeight)
    }

    /// Keeps the active reader notice and its actions on the same line as the ordinary sheet gutters.
    package static func statusLine(label: NSTextField, actions: [NSButton]) -> NSStackView {
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [label, spacer] + actions)
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = spacing
        bar.translatesAutoresizingMaskIntoConstraints = false
        return bar
    }

    /// Return and Enter in the receipt table open the selected person's profile.
    package final class ReceiptReaderTable: NSTableView {
        /// Opens the given reader.
        package var onOpen: ((Int) -> Void)?

        /// Preserves native list movement and routes only a focused reader's activation.
        override package func keyDown(with event: NSEvent) {
            if event.keyCode == 36 || event.keyCode == 76, selectedRow >= 0 {
                openRow(selectedRow)
                return
            }
            super.keyDown(with: event)
        }

        /// Takes the same local action as Return, including for Accessibility.
        package func openRow(_ row: Int) {
            onOpen?(row)
        }
    }

    /// A reader with their portrait, name and read time, spoken as a single accessible cell.
    package final class Cell: NSTableCellView {
        /// The reader's retained portrait.
        package let portrait: NSView

        /// Builds the cell with its current name and localized time.
        package init(portrait: NSView, name: String, time: String, spoken: String, nameFont: NSFont, nameInk: NSColor,
                     timeFont: NSFont, timeInk: NSColor) {
            self.portrait = portrait
            super.init(frame: .zero)
            let body = CompactListRowView(variant: ReceiptReaderList.rowVariant, leading: portrait)
            body.title.stringValue = name
            body.title.font = nameFont
            body.title.textColor = nameInk
            body.detail.stringValue = time
            body.detail.font = timeFont
            body.detail.textColor = timeInk
            body.detail.isHidden = time.isEmpty
            body.frame = bounds
            body.autoresizingMask = [.width, .height]
            addSubview(body)
            setAccessibilityElement(true)
            setAccessibilityRole(.cell)
            setAccessibilityLabel(spoken)
        }

        /// Reader cells are built from the reader's current data.
        package required init?(coder: NSCoder) { nil }
    }
}
