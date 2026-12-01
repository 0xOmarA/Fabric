package import AppKit

/// Fits the sticker picker to the containing composer pane in unflipped window coordinates.
nonisolated package enum ComposerStickerPlacement {
    /// The desired width stays inside both horizontal margins.
    package static func width(_ desired: CGFloat, within pane: CGRect?) -> CGFloat {
        guard let pane else { return desired }
        return min(desired, max(pane.width - 2 * ComposerStickerMetrics.paneInset, 0))
    }

    /// The preferred size is clipped to the free space above the button, never beyond the pane.
    package static func frame(size: CGSize, anchor: CGRect, pane: CGRect?) -> CGRect {
        let width = width(size.width, within: pane)
        var x = anchor.midX - width / 2
        let floor = anchor.maxY + ComposerStickerMetrics.anchorGap
        var height = size.height
        if let pane {
            let inset = ComposerStickerMetrics.paneInset
            x = min(max(x, pane.minX + inset), pane.maxX - inset - width)
            height = min(height, max(pane.maxY - ComposerStickerMetrics.topInset - floor, 0))
        }
        return CGRect(x: x, y: floor, width: width, height: height)
    }

    /// Fits whole cells and never changes the target's physical pitch.
    package static func columns(for width: CGFloat) -> Int {
        min(max(Int((width / ComposerStickerMetrics.cell).rounded(.down)), 1), ComposerStickerMetrics.columns)
    }

    /// Keeps two grid rows where they fit and gives an open disclosure a readable viewport in a short picker.
    package static func disclosureHeight(available: CGFloat, desired: CGFloat) -> CGFloat {
        let preservingGrid = available - ComposerStickerMetrics.protectedRows * ComposerStickerMetrics.cell
        let readingHeight = preservingGrid >= ComposerStickerFrames.encryptionLineHeight ? preservingGrid : ComposerStickerMetrics.cell
        return min(desired, available, readingHeight)
    }
}
