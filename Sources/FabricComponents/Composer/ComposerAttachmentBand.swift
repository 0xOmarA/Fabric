package import AppKit

/// The composer shows up to two wrapping chip rows and scrolls the rest (DESIGN C56).
package final class ComposerAttachmentBand: NSScrollView {
    /// Six points of clear space leave room for the Remove overhang.
    private static let overhang = ComposerAttachmentMetrics.removeOverlap
    /// The scrollable chip group.
    package let chips = ChipDocument()

    /// Installs the transparent native scroll area over the full chip document.
    package init() {
        super.init(frame: .zero)
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        documentView = chips
    }

    /// Chip bands are assembled in code.
    package required init?(coder: NSCoder) { nil }

    /// Counts rows using the same wrap condition that positions the chip targets.
    nonisolated package static func rowCount(widths: [CGFloat], available: CGFloat) -> Int {
        wrapping(widths: widths, available: available) { _, _, _ in }
    }

    /// The viewport keeps no more than two rows visible without scrolling.
    nonisolated package static func visibleHeight(rows: Int) -> CGFloat {
        let visible = min(rows, ComposerAttachmentMetrics.visibleRows)
        guard visible > 0 else { return 0 }
        return CGFloat(visible) * ComposerAttachmentMetrics.height + CGFloat(visible - 1) * ComposerAttachmentMetrics.gap
    }

    /// Places both the viewport and the full chip list, leaving room for the top trailing Remove buttons.
    package func place(
        chipViews: [NSView], sizes: [CGSize], under editor: CGRect, height: CGFloat, direction: NSUserInterfaceLayoutDirection
    ) {
        isHidden = chipViews.isEmpty
        guard !isHidden else { return }
        let width = editor.width + 2 * Self.overhang
        let top = editor.maxY + ComposerAttachmentMetrics.gap - Self.overhang
        frame = CGRect(x: editor.minX - Self.overhang, y: top, width: width, height: height + Self.overhang)
        let rows = Self.wrapping(widths: sizes.map(\.width), available: editor.width) { index, offset, row in
            let size = sizes[index]
            let leading = Self.overhang + offset
            let x = direction == .rightToLeft ? width - leading - size.width : leading
            let y = Self.overhang + CGFloat(row) * (ComposerAttachmentMetrics.height + ComposerAttachmentMetrics.gap)
            chipViews[index].frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
        let contentHeight = Self.overhang + CGFloat(rows) * ComposerAttachmentMetrics.height + CGFloat(max(rows - 1, 0)) * ComposerAttachmentMetrics.gap
        chips.frame = CGRect(x: 0, y: 0, width: width, height: contentHeight)
    }

    /// Uses one wrapping order for measuring and mounting the same chips.
    private nonisolated static func wrapping(widths: [CGFloat], available: CGFloat, at place: (Int, CGFloat, Int) -> Void) -> Int {
        var rows = 0
        var x: CGFloat = 0
        for (index, width) in widths.enumerated() {
            if rows == 0 || x + width > available {
                rows += 1
                x = 0
            }
            place(index, x, rows - 1)
            x += width + ComposerAttachmentMetrics.gap
        }
        return rows
    }

    /// The first row and its overhang start at the top of the document.
    package final class ChipDocument: NSView {
        /// Arranges wrapping rows from the leading top edge.
        override package var isFlipped: Bool { true }
    }
}
