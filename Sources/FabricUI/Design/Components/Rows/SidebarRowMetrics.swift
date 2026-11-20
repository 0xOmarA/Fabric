package import AppKit

/// The shipped sidebar row metrics in DESIGN.md §3.4.4, §3.5.5, §3.5.6 and C34.
nonisolated package enum SidebarRowMetrics {
    /// The pitch of a result in Mentions.
    package static let mentionHeight = MetricToken.mentionsRow.numbers[0]
    /// The sender's portrait size.
    static let mentionAvatar = MetricToken.mentionsRow.numbers[1]
    /// The leading and trailing margins of the result and the pagination footer.
    package static let mentionInset = FabricMetric[.space16]
    /// The gap from the sender's portrait to their name and snippet.
    static let mentionAvatarGap = FabricMetric[.space8]
    /// The distance to the context line from the row's top.
    static let mentionContextTop = FabricMetric[.space8]
    /// The room and time label's measured box.
    static let mentionContextHeight = FabricMetric[.space16]
    /// The top of the face and sender line.
    static let mentionSenderTop = mentionContextTop + mentionContextHeight + FabricMetric[.space4]
    /// The sender label's measured box.
    static let mentionSenderHeight: CGFloat = 18
    /// The top of the message beneath the name.
    static let mentionSnippetTop = mentionSenderTop + mentionSenderHeight + FabricMetric[.space2]
    /// The clearance under the message's last line.
    static let mentionSnippetBottom = FabricMetric[.space4]
    /// Maximum lines before truncating the message.
    static let mentionSnippetLines = 2
    /// Decode at twice the portrait's point size to keep photos sharp.
    static let avatarScale: CGFloat = 2
    /// The mute glyph is a point smaller than the trailing glyphs.
    static let mutedGlyphReduction: CGFloat = 1
    /// The full-width divider between DM previews.
    static let dmSeparatorHeight: CGFloat = 1
    /// Focus stroke width inside the row fill (SM64).
    static let focusStrokeWidth = FabricMetric[.space2]
    /// Path inset so the outer edge sits two points inside the fill (SM64).
    static let focusStrokeInset = FabricMetric[.space2] + focusStrokeWidth / 2
    /// The radius of the focus path, inside the six-point outline (C34).
    static let focusStrokeRadius = FabricMetric[.space6] - focusStrokeWidth / 2
    /// The measured baseline correction for a run-in status suffix.
    static let suffixBaselineAdjustment: CGFloat = 0.5
    /// The gap between a muted room's text and its bell (sidebar/041).
    static let muteGap: CGFloat = 10
    /// Padding on either side of the cell's text.
    static let labelPadding = FabricMetric[.space2]
    /// Space for about six letters and an ellipsis beside the date at ordinary widths.
    static let standardNameFloor: CGFloat = 64
}

/// The standard row's geometry, the reference's DM list measured at 1.5 px/pt (sidebar/011, sidebar/009): the 36 pt
/// avatar 16 pt from the leading edge and the row's top; the name's text at x 60 on a line centred 23 pt from the top
/// (its baseline at 28.7, as measured), the time in 13 pt on it at the trailing end; the preview in 15 pt on 21 pt lines
/// from 35 pt down, at most two; the row ending 17 pt under its last line. A row with one line is 73 pt, the measured 110 px;
/// one with two 94 pt; one with no preview 68 pt, its name centred on the avatar, so no row keeps an empty band.
nonisolated package enum StandardRowGeometry {
    /// The avatar's side.
    package static let avatarSide: CGFloat = 36
    /// The avatar from the leading edge.
    package static let leading: CGFloat = 16
    /// The avatar from the row's top.
    package static let avatarTop: CGFloat = 16
    /// The text from the leading edge: 8 pt after the avatar.
    package static let textX: CGFloat = leading + avatarSide + 8
    /// The centre of the name line on a row with a preview.
    package static let nameCentre: CGFloat = 23
    /// The top of the first preview line.
    package static let previewTop: CGFloat = 35
    /// The preview's line pitch.
    package static let previewLineHeight: CGFloat = 21
    /// The preview's size (the reference body's 15 pt).
    package static let previewSize: CGFloat = 15
    /// The time's size (the reference time's 13 pt).
    package static let timeSize: CGFloat = 13
    /// The space under the last preview line.
    package static let bottom: CGFloat = 17

    /// The height of a row whose preview lays out on `previewLines` lines (0, 1 or 2).
    package static func height(previewLines: Int) -> CGFloat {
        let lines = min(max(previewLines, 0), 2)
        guard lines > 0 else {
            return avatarTop * 2 + avatarSide
        }
        return previewTop + CGFloat(lines) * previewLineHeight + bottom
    }

    /// The width the first preview line may take in a row `rowWidth` wide: from the text's x to the trailing inset.
    package static func previewWidth(rowWidth: CGFloat, trailingInset: CGFloat) -> CGFloat {
        max(rowWidth - trailingInset - textX, 0)
    }

    /// How many lines `text` lays out on in `font` at `width`: none for no text, two at most (the second truncates).
    package static func previewLines(_ text: String, font: NSFont, width: CGFloat) -> Int {
        let lines = PreviewLines.split(text, font: font, firstWidth: width)
        if lines.first.isEmpty {
            return 0
        }
        return lines.second == nil ? 1 : 2
    }
}
