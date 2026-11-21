package import AppKit

/// The measured flow of recipient chips and the native editor in New Message and people forms (DESIGN 3.17.1).
nonisolated package enum PeopleTokenLayout {
    /// Chips, including their avatars, take one measured row.
    package static let height: CGFloat = 32
    /// A provisional editor width before its room form places it.
    package static let initialWidth: CGFloat = 400
    /// Horizontal spacing between chips.
    private static let gap: CGFloat = 4
    /// Vertical spacing between lines.
    package static let lineGap: CGFloat = 2
    /// The native editor has a 20 pt text line centred inside the token row.
    private static let lineHeight: CGFloat = 20
    /// An editor after chips gets enough room to finish the next token.
    private static let minimumEditorWidth: CGFloat = 80
    /// Space the native editor needs beyond its typed text.
    private static let editorPadding: CGFloat = 12

    /// The same flow result determines the live editor frame and the wrapped field's measured height.
    package static func arrange(
        chipWidths: [CGFloat], editorTextWidth: CGFloat, in width: CGFloat
    ) -> (chips: [CGRect], field: CGRect, height: CGFloat) {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var frames: [CGRect] = []
        for chip in chipWidths {
            if x > 0, x + chip > width {
                x = 0
                y += height + lineGap
            }
            frames.append(CGRect(x: x, y: y, width: min(chip, width), height: height))
            x += chip + gap
        }
        let wanted = max(chipWidths.isEmpty ? width : minimumEditorWidth, editorTextWidth + editorPadding)
        if x > 0, x + wanted > width {
            x = 0
            y += height + lineGap
        }
        let field = CGRect(x: x, y: y + (height - lineHeight) / 2, width: max(width - x, lineHeight), height: lineHeight)
        return (frames, field, y + height)
    }

    /// Converts the measured field height to a visible line count.
    package static func lines(for fieldHeight: CGFloat) -> Int {
        Int(((fieldHeight + lineGap) / (height + lineGap)).rounded())
    }
}
