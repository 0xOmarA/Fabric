package import Foundation

/// Attachment remove target geometry from DESIGN C56.
nonisolated package enum ComposerAttachmentMetrics {
    /// Remove's dark disc, and the side the file title keeps clear of it.
    package static let removeSide: CGFloat = 20
    /// Remove's hit target, which overhangs the chip's top trailing corner as Slack's does.
    package static let removeTarget: CGFloat = 22
    /// How far Remove's target rises above the chip.
    package static let removeOverhangTop: CGFloat = 10
    /// How far Remove's target reaches past the chip's trailing edge.
    package static let removeOverhangTrailing: CGFloat = 12
    /// How far a file chip's Remove target reaches past its trailing edge, a little less than a picture's.
    package static let fileRemoveOverhangTrailing: CGFloat = 10
    /// The target's inset from the edges of the chip.
    package static let removeInset: CGFloat = 4
    /// The file or visual chip height.
    package static let height: CGFloat = 62
    /// The file chip width.
    package static let fileWidth: CGFloat = 234
    /// How far the chips start before the text column.
    package static let galleryOutdent: CGFloat = 4
    /// The gap between chips.
    package static let gap: CGFloat = 12
    /// The file chip's corner radius.
    package static let radius: CGFloat = 12
    /// A picture's thumbnail corner radius, Slack's.
    package static let thumbnailRadius: CGFloat = 12
    /// The space between the text and the chips, Slack's.
    package static let textGap: CGFloat = 16
    /// The space between the chips and the tool row, Slack's.
    package static let toolGap: CGFloat = 9
    /// The file icon tile radius.
    package static let tileRadius: CGFloat = 8
    /// The file icon tile size.
    package static let tileSide: CGFloat = 36
    /// The leading inset of the file tile.
    package static let tileLeading: CGFloat = 13
    /// The document symbol size.
    package static let fileIconSide: CGFloat = 17
    /// The space between the tile and file labels.
    package static let labelGap: CGFloat = 12
    /// The labels leave room at the trailing edge.
    package static let labelTrailing: CGFloat = 10
    /// The file title top edge.
    package static let titleTop: CGFloat = 10.5
    /// The file title line height.
    package static let titleHeight: CGFloat = 20
    /// The file type line top edge.
    package static let typeTop: CGFloat = 33
    /// The file type line height.
    package static let typeHeight: CGFloat = 17
    /// The fallback photo or video symbol.
    package static let visualGlyphSide: CGFloat = 20
    /// The centred fallback symbol slot.
    package static let visualGlyphSlot: CGFloat = 24
    /// The insets of the duration badge and its play symbol.
    package static let badgeInset: CGFloat = 4
    /// The duration badge corner radius.
    package static let badgeRadius: CGFloat = 8
    /// The video duration badge height.
    package static let badgeHeight: CGFloat = 16
    /// The badge play glyph width.
    package static let badgeGlyphSide: CGFloat = 7
    /// The badge play glyph frame height.
    package static let badgeGlyphHeight: CGFloat = 8
    /// Space between the badge glyph and duration.
    package static let badgeGap: CGFloat = 3
    /// The duration badge trailing padding.
    package static let badgeTrailing: CGFloat = 6
    /// The video duration top inset in the badge.
    package static let badgeTextTop: CGFloat = 1
    /// The video duration line height.
    package static let badgeTextHeight: CGFloat = 14
    /// The file name font size.
    package static let nameSize: CGFloat = 15
    /// The file type font size.
    package static let detailSize: CGFloat = 13
    /// The video duration font size.
    package static let durationSize: CGFloat = 10
    /// The chip band keeps two full rows visible before scrolling.
    package static let visibleRows = 2
    /// A decoded visual attachment preview never needs a larger source.
    package static let previewPixelLimit = 180
}
