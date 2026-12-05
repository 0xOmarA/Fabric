package import Foundation

/// The standard row's geometry, the reference's DM list measured at 1.5 px/pt (sidebar/011, sidebar/009): the 36 pt
/// avatar 16 pt from the leading edge and the row's top; the name's text at x 60 on a line centred 23 pt from the top
/// (its baseline at 28.7, as measured), the time in 13 pt on it at the trailing end; the preview in 15 pt on 21 pt lines
/// from 35 pt down on one line ending in an ellipsis, as Slack's DMs page, with its hairline under it. With no preview
/// the row is 68 pt and its name is centred on the avatar.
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
    /// The draft pencil's square after the time.
    package static let draftSide: CGFloat = 16
    /// The space under the preview line, the hairline included.
    package static let bottom: CGFloat = 18

    /// The height of a row whose preview lays out on `previewLines` lines: Slack's one line for any preview.
    package static func height(previewLines: Int) -> CGFloat {
        let lines = min(max(previewLines, 0), 1)
        guard lines > 0 else {
            return avatarTop * 2 + avatarSide
        }
        return previewTop + CGFloat(lines) * previewLineHeight + bottom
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
