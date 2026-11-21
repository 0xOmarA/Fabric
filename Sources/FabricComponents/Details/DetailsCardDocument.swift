package import AppKit

/// The scrolling card column shared by About and the pages it pushes (DESIGN §3.13.2).
nonisolated package enum DetailsCardDocumentMetrics {
    /// Above the first card or placeholder.
    package static let top: CGFloat = 16
    /// Between two cards or a card and its loading row.
    package static let gap: CGFloat = 16
    /// After the final item.
    package static let foot: CGFloat = 24
}

/// A top-aligned Details card column that grows to fit the same children it lays out.
package final class DetailsCardDocument: NSView {
    /// The documents use the same top-to-bottom coordinates.
    override package var isFlipped: Bool { true }

    /// Sizes the document to the viewport or to the rows, whichever needs more room.
    package func fitSections(
        _ sections: [DetailsSection], viewport: CGSize, columnWidth: CGFloat, inset: CGFloat,
        placeholder: NSView? = nil, placeholderHeight: CGFloat = 0
    ) {
        let width = max(columnWidth - 2 * inset, 0)
        var y = DetailsCardDocumentMetrics.top
        for section in sections {
            let height = section.height(forWidth: width)
            section.frame = CGRect(x: inset, y: y, width: width, height: height)
            y += height + DetailsCardDocumentMetrics.gap
        }
        if let placeholder {
            placeholder.frame = CGRect(x: inset, y: y, width: width, height: placeholderHeight)
            y += placeholderHeight
        } else if !sections.isEmpty {
            y -= DetailsCardDocumentMetrics.gap
        }
        frame = CGRect(origin: .zero, size: CGSize(width: viewport.width, height: max(y + DetailsCardDocumentMetrics.foot, viewport.height)))
    }
}
