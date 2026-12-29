package import AppKit

/// The Files tab's tile grid: tiles keep their width, and Slack's landscape shape, and the grid wraps, a column added only when another whole tile
/// fits, so widening the tab never shrinks a tile (B-30: a fit stretched between 120 and 160 pt shrank them from 160 to
/// 120 pt for one point of width); a tab narrower than one tile shows one tile its width. Includes the vertical anchor
/// used when the column count changes.
nonisolated package struct FileGridGeometry: Equatable {
    /// The calculated number of columns.
    package let columns: Int
    /// All tiles have the same measured width.
    package let side: CGFloat
    /// Include the unused width in layout identity. Even when the column count stays
    /// the same a resize changes the section inset AppKit caches.
    package let trailingInset: CGFloat
    /// The picture keeps its landscape shape independently of the caption.
    package var height: CGFloat { (side * 9 / 16).rounded() + FileEntryMetrics.captionHeight }

    /// Fits the grid inside the tab's two insets.
    package init(width: CGFloat) {
        let gap = FileEntryMetrics.gap
        let tile = FileEntryMetrics.tileWidth
        let available = max(width - 2 * FileEntryMetrics.tabInset, 1)
        columns = max(Int(((available + gap) / (tile + gap)).rounded(.down)), 1)
        side = min(tile, available.rounded(.down))
        let occupied = CGFloat(columns) * side + CGFloat(columns - 1) * gap
        trailingInset = FileEntryMetrics.tabInset + max(available.rounded(.down) - occupied, 0)
    }

    /// The vertical pitch, including the gap after each row.
    private var pitch: CGFloat { height + FileEntryMetrics.gap }

    /// Where to scroll after reflow so the leading visible tile keeps its offset from the top edge.
    package func offset(keeping offset: CGFloat, from previous: FileGridGeometry, itemCount: Int) -> CGFloat {
        guard offset > 0, itemCount > 0 else { return 0 }
        let rowAtTop = Int(offset / previous.pitch)
        let offsetInRow = offset - CGFloat(rowAtTop) * previous.pitch
        let firstVisibleRow = offsetInRow >= previous.height ? rowAtTop + 1 : rowAtTop
        let item = min(itemCount - 1, firstVisibleRow * previous.columns)
        let row = item / previous.columns
        let fromTop = offset - CGFloat(row) * previous.pitch
        let nextRow = item / columns
        return CGFloat(nextRow) * pitch + min(fromTop, pitch - 1)
    }
}

/// The placeholder frames occupy the same two gutters and row pitch as the loaded Files content.
package enum FileLoadingLayout {
    /// Produces two rows of photos and videos at the current tile fit.
    package static func previews(width: CGFloat) -> [CGRect] {
        let metrics = FileEntryMetrics.self
        let geometry = FileGridGeometry(width: width)
        let across = geometry.side + metrics.gap
        let down = geometry.height + metrics.gap
        return (0..<(metrics.visualSkeletonRows * geometry.columns)).map { index in
            CGRect(x: metrics.tabInset + CGFloat(index % geometry.columns) * across, y: CGFloat(index / geometry.columns) * down,
                   width: geometry.side, height: geometry.height)
        }
    }

    /// Produces four document silhouettes with the loaded row pitch.
    package static func documents(barHeight: CGFloat) -> [CGRect] {
        let metrics = FileEntryMetrics.self
        return (0..<metrics.documentSkeletonRows).flatMap { index -> [CGRect] in
            let top = CGFloat(index) * metrics.documentPitch + metrics.skeletonTop
            let label = metrics.tabInset + metrics.skeletonLabelLead
            return [
                CGRect(x: metrics.tabInset + metrics.gap, y: top, width: metrics.documentThumbnail, height: metrics.documentThumbnail),
                CGRect(x: label, y: top + metrics.skeletonNameOffset, width: metrics.skeletonNameWidth, height: barHeight),
                CGRect(x: label, y: top + metrics.skeletonMetaOffset, width: metrics.skeletonMetaWidth, height: barHeight),
            ]
        }
    }
}
