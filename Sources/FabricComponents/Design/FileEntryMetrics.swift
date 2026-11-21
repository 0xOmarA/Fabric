package import AppKit

/// Sizes and spacing of the Files tab's two card roles, DESIGN 3.13.8.
nonisolated package enum FileEntryMetrics {
    /// A document card's height within the list.
    package static let documentHeight: CGFloat = 56
    /// The gap between both document rows and visual tiles.
    package static let gap: CGFloat = 8
    /// The document thumbnail's side.
    package static let documentThumbnail: CGFloat = 36
    /// The document thumbnail's radius.
    static let documentThumbnailRadius: CGFloat = 6
    /// The rounded card's radius.
    static let radius: CGFloat = 8
    /// The edge at rest.
    static let edge: CGFloat = 1
    /// The edge of a focused, selected card.
    static let selectedEdge: CGFloat = 1.5
    /// Document name and metadata typography.
    package static let documentName: CGFloat = 14
    /// Document metadata type size.
    package static let documentMeta: CGFloat = 12
    /// The file glyph in a document thumbnail.
    package static let fileGlyph: CGFloat = 16
    /// The missing image's symbol size.
    package static let visualGlyph: CGFloat = 24
    /// The aspect of the region in which the placeholder fits.
    static let placeholderInset: CGFloat = 1.0 / 3
    /// The height of the icon's document frame.
    static let fileGlyphHeight: CGFloat = 20
    /// The width of the icon's document frame.
    static let fileGlyphWidth: CGFloat = 18
    /// Thumbnail and text, and trailing document actions.
    static let documentGap: CGFloat = 12
}
