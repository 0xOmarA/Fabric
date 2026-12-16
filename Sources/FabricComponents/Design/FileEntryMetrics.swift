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
    /// The tab's default body before its host places it.
    static let defaultTabSize = CGSize(width: 720, height: 520)
    /// The Files card's header height: the search field, the pills and the space under them.
    package static let tabHeader: CGFloat = 122
    /// The search field's top.
    static let searchTop: CGFloat = 20
    /// The search field's height.
    static let searchHeight: CGFloat = 36
    /// The pills' and the select's top.
    static let pillTop: CGFloat = 78
    /// Both side gutters for tiles, documents and the footer.
    package static let tabInset: CGFloat = 16
    /// The supported tile sides.
    static let tileSides: ClosedRange<CGFloat> = 120...167
    /// A tile's height over its width, Slack's landscape tile.
    static let tileAspect: CGFloat = 140.0 / 167
    /// The footer when a status or an action is present.
    static let tabFooter: CGFloat = 32
    /// The line measure for the count and footer text.
    static let lineHeight: CGFloat = 16
    /// Files tab count and footer type.
    package static let tabMetaType: CGFloat = 12
    /// Whole document row pitch, shared by loaded cards and the loading silhouette.
    package static let documentPitch = documentHeight + gap
    /// The four placeholder rows shown while the first documents load.
    package static let documentSkeletonRows = 4
    /// The two placeholder rows shown while the first pictures load.
    package static let visualSkeletonRows = 2
    /// First line of a document skeleton, below its thumbnail's top.
    package static let skeletonNameOffset: CGFloat = 6
    /// Second line of a document skeleton, below its thumbnail's top.
    package static let skeletonMetaOffset: CGFloat = 22
    /// The name line's resting silhouette.
    package static let skeletonNameWidth: CGFloat = 210
    /// The metadata line's resting silhouette.
    package static let skeletonMetaWidth: CGFloat = 140
    /// The first line starts after the thumbnail and its gap.
    package static let skeletonLabelLead: CGFloat = 48
    /// The first thumbnail's top inset inside a full document card.
    package static let skeletonTop = (documentHeight - documentThumbnail) / 2
    /// The filter menu's distance below its button.
    package static let filterMenuGap: CGFloat = 4
}
