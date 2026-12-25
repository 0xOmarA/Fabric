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
        rowStarts(widths: widths, available: available).count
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
        // Preserve the existing wrap points. Give each long title its share of unused
        // space on its own line while leaving room for the trailing Remove target.
        let gap = ComposerAttachmentMetrics.gap
        let starts = Self.rowStarts(widths: sizes.map(\.width), available: editor.width)
        let rows = starts.count
        for (row, start) in starts.enumerated() {
            let range = start..<(row + 1 < rows ? starts[row + 1] : sizes.count)
            let available = max(1, width - ComposerAttachmentMetrics.removeOverhangTrailing)
            let occupied = range.reduce(CGFloat(range.count - 1) * gap) { $0 + sizes[$1].width }
            let spare = max(0, available - occupied)
            let extra = range.map { index in
                max(0, ((chipViews[index] as? ComposerAttachmentChip)?.desiredWidth ?? 0) - sizes[index].width)
            }
            let factor = min(1, spare / max(1, extra.reduce(0, +)))
            var offset: CGFloat = 0
            for index in range {
                let chipWidth = min(available, sizes[index].width + (extra[index - start] * factor).rounded(.down))
                let x = direction == .rightToLeft ? width - offset - chipWidth : offset
                let y = overhang + CGFloat(row) * (ComposerAttachmentMetrics.height + gap)
                chipViews[index].frame = CGRect(x: x, y: y, width: chipWidth, height: sizes[index].height)
                offset += chipWidth + gap
            }
        }
        // Each chip's Remove sits above every chip, so its disc can overhang the corner.
        for case let chip as ComposerAttachmentChip in chipViews {
            chips.position(chip)
        }
        let contentHeight = overhang + CGFloat(rows) * ComposerAttachmentMetrics.height + CGFloat(max(rows - 1, 0)) * ComposerAttachmentMetrics.gap
        chips.frame = CGRect(x: 0, y: 0, width: width, height: contentHeight)
    }

    /// Uses one wrapping order for measuring and mounting the same chips.
    private nonisolated static func rowStarts(widths: [CGFloat], available: CGFloat) -> [Int] {
        var starts: [Int] = []
        var x: CGFloat = 0
        for (index, width) in widths.enumerated() {
            if index == 0 || x + width > available {
                starts.append(index)
                x = 0
            }
            x += width + ComposerAttachmentMetrics.gap
        }
        return starts
    }

    /// Choosing a name in the review menu brings the entire tile and its Remove control into reach.
    package func reveal(_ chip: ComposerAttachmentChip) {
        guard chip.isDescendant(of: chips) else { return }
        _ = chips.scrollToVisible(chip.frame.union(chip.removeOverlay.frame))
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
