package import AppKit

/// The Files tab's 120–160 pt tile fit, including the vertical anchor used when the column count changes.
nonisolated package struct FileGridGeometry: Equatable {
    /// The calculated number of columns.
    package let columns: Int
    /// All tiles have the same measured side.
    package let side: CGFloat

    /// Fits the grid inside the tab's two insets.
    package init(width: CGFloat) {
        let gap = FileEntryMetrics.gap
        let range = FileEntryMetrics.tileSides
        let available = max(width - 2 * FileEntryMetrics.tabInset, range.lowerBound)
        var count = max(Int(((available + gap) / (range.upperBound + gap)).rounded(.up)), 1)
        var measure = (available - gap * CGFloat(count - 1)) / CGFloat(count)
        while measure < range.lowerBound, count > 1 {
            count -= 1
            measure = (available - gap * CGFloat(count - 1)) / CGFloat(count)
        }
        columns = count
        side = min(measure.rounded(.down), range.upperBound)
    }

    /// The vertical pitch, including the gap after each row.
    private var pitch: CGFloat { side + FileEntryMetrics.gap }

    /// Where to scroll after reflow so the leading visible tile keeps its offset from the top edge.
    package func offset(keeping offset: CGFloat, from previous: FileGridGeometry, itemCount: Int) -> CGFloat {
        guard offset > 0, itemCount > 0 else { return 0 }
        let rowAtTop = Int(offset / previous.pitch)
        let offsetInRow = offset - CGFloat(rowAtTop) * previous.pitch
        let firstVisibleRow = offsetInRow >= previous.side ? rowAtTop + 1 : rowAtTop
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
        let pitch = geometry.side + metrics.gap
        return (0..<(metrics.visualSkeletonRows * geometry.columns)).map { index in
            CGRect(x: metrics.tabInset + CGFloat(index % geometry.columns) * pitch, y: CGFloat(index / geometry.columns) * pitch,
                   width: geometry.side, height: geometry.side)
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
