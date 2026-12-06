package import Foundation

/// The standard row's geometry, Slack's DMs list (audit/dms-history): the 36 pt avatar 16 pt from the leading edge and
/// the row's top; the name's text at x 60 on a line centred 23 pt from the top, wrapping by word onto further lines,
/// the time in 13 pt on its first line at the trailing end; the preview in 15 pt on lines of the name's pitch under the
/// name, at most two, the second ending in an ellipsis, with the hairline under it. With no preview the row is 68 pt
/// and its name is centred on the avatar.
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
    /// The top of the first preview line under a one-line name.
    package static let previewTop: CGFloat = 34.5
    /// The preview's line pitch.
    package static let previewLineHeight: CGFloat = 22.5
    /// The pitch of a wrapped name's lines.
    package static let nameLineHeight: CGFloat = 22.5
    /// The space between the name's wrapping width and the time.
    package static let nameTimeGap: CGFloat = 12
    /// The preview's size (the reference body's 15 pt).
    package static let previewSize: CGFloat = 15
    /// The time's size (the reference time's 13 pt).
    package static let timeSize: CGFloat = 13
    /// The draft pencil's square after the time.
    package static let draftSide: CGFloat = 16
    /// The space under the preview line, the hairline included.
    package static let bottom: CGFloat = 17

    /// The height of a row whose preview lays out on `previewLines` lines, at most two, under a name on `nameLines`.
    package static func height(previewLines: Int, nameLines: Int = 1) -> CGFloat {
        let lines = min(max(previewLines, 0), 2)
        let extra = CGFloat(max(nameLines, 1) - 1) * nameLineHeight
        guard lines > 0 else {
            return avatarTop * 2 + avatarSide + extra
        }
        return previewTop + extra + CGFloat(lines) * previewLineHeight + bottom
    }

    /// The width the first preview line may take in a row `rowWidth` wide: from the text's x to the trailing inset.
    package static func previewWidth(rowWidth: CGFloat, trailingInset: CGFloat) -> CGFloat {
        max(rowWidth - trailingInset - textX, 0)
    }

    /// How close to the width a preview's one-line width must be for its lines to be typeset at that width rather than
    /// read from the width: the line break's own rounding stays well inside it.
    private static let boundary: CGFloat = 1

    /// The lines a preview `extent` wide on one line takes at `width`: none for no text, one when it fits with room to
    /// spare, two when it is wider; nil within `boundary` of the width, where only the line break itself can say.
    package static func previewLines(extent: CGFloat, isEmpty: Bool, width: CGFloat) -> Int? {
        if isEmpty {
            return 0
        }
        if extent <= width - boundary {
            return 1
        }
        return extent >= width + boundary ? 2 : nil
    }
}
