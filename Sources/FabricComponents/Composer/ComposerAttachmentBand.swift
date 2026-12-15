package import AppKit

/// The composer shows up to two wrapping chip rows and scrolls the rest (DESIGN C56).
package final class ComposerAttachmentBand: NSScrollView {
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

    /// Places both the viewport and the full chip list.
    package func place(
        chipViews: [NSView], sizes: [CGSize], under editor: CGRect, height: CGFloat, direction: NSUserInterfaceLayoutDirection
    ) {
        isHidden = chipViews.isEmpty
        guard !isHidden else { return }
        // The chips start a little before the text column, as Slack's gallery does, and wrap at the column's width.
        let outdent = ComposerAttachmentMetrics.galleryOutdent
        let width = editor.width + outdent
        // The band reaches up into the gap above it, so each chip's Remove can overhang its top corner.
        let overhang = ComposerAttachmentMetrics.removeOverhangTop
        let top = editor.maxY + ComposerAttachmentMetrics.textGap - overhang
        let left = direction == .rightToLeft ? editor.minX : editor.minX - outdent
        frame = CGRect(x: left, y: top, width: width, height: height + overhang)
        let rows = Self.wrapping(widths: sizes.map(\.width), available: editor.width) { index, offset, row in
            let size = sizes[index]
            let x = direction == .rightToLeft ? width - offset - size.width : offset
            let y = overhang + CGFloat(row) * (ComposerAttachmentMetrics.height + ComposerAttachmentMetrics.gap)
            chipViews[index].frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
        // Each chip's Remove sits above every chip, so its disc can overhang the corner.
        for case let chip as ComposerAttachmentChip in chipViews {
            chips.position(chip)
        }
        let contentHeight = overhang + CGFloat(rows) * ComposerAttachmentMetrics.height + CGFloat(max(rows - 1, 0)) * ComposerAttachmentMetrics.gap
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

    /// The first row starts at the top of the document.
    package final class ChipDocument: NSView {
        /// Arranges wrapping rows from the leading top edge.
        override package var isFlipped: Bool { true }

        /// Keep the overlays above the entire row without restacking them on every layout.
        package func append(_ chip: ComposerAttachmentChip) {
            addSubview(chip, positioned: .below, relativeTo: subviews.first { $0 is RemoveOverlay })
        }

        /// A chip's Remove joins the document with the chip, so focus can reach it before the next layout.
        override package func didAddSubview(_ subview: NSView) {
            super.didAddSubview(subview)
            if let chip = subview as? ComposerAttachmentChip {
                addSubview(chip.removeOverlay)
                position(chip)
            }
        }

        /// Puts `chip`'s Remove over its top trailing corner.
        fileprivate func position(_ chip: ComposerAttachmentChip) {
            chip.removeOverlay.frame = chip.removeFrame.offsetBy(dx: chip.frame.minX, dy: chip.frame.minY)
        }
    }
}
