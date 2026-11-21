package import AppKit

/// The fixed space reserved in a document row for its C51 action bar.
nonisolated package enum FileDocumentActionLayout {
    /// Inset from the document card's trailing edge.
    private static let trailingInset: CGFloat = 12
    /// Clearance between the filename and the action bar.
    private static let textClearance: CGFloat = 8
    /// The filename's top above the row midpoint.
    private static let nameOffset: CGFloat = 19
    /// The filename's one-line height.
    private static let nameHeight: CGFloat = 18
    /// The metadata's top below the midpoint.
    private static let metadataOffset: CGFloat = 1
    /// The metadata's one-line height.
    private static let metadataHeight: CGFloat = 16

    /// The first action's leading edge in a row that may offer all four actions.
    package static func barLeading(rowWidth: CGFloat, textLeading: CGFloat, barWidth: CGFloat) -> CGFloat {
        max(rowWidth - trailingInset - barWidth, textLeading)
    }

    /// Both text frames keep their measure while the action bar opens or closes.
    package static func textFrames(in row: CGSize, leading: CGFloat, reservedBarWidth: CGFloat) -> (name: CGRect, metadata: CGRect) {
        let bar = barLeading(rowWidth: row.width, textLeading: leading, barWidth: reservedBarWidth)
        let width = max(bar - textClearance - leading, 0)
        let midpoint = row.height / 2
        return (
            CGRect(x: leading, y: midpoint - nameOffset, width: width, height: nameHeight),
            CGRect(x: leading, y: midpoint + metadataOffset, width: width, height: metadataHeight)
        )
    }
}
