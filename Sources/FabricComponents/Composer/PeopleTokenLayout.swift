package import AppKit

/// The measured flow of recipient chips and the native editor in New Message and people forms (DESIGN 3.17.1).
nonisolated package enum PeopleTokenLayout {
    /// Chips, including their avatars, take one measured row.
    package static let height: CGFloat = 32
    /// A chip in the window header, with room around its inset portrait.
    package static let compactHeight: CGFloat = 26
    /// A provisional editor width before its room form places it.
    package static let initialWidth: CGFloat = 400
    /// Horizontal spacing between chips.
    private static let gap: CGFloat = 4
    /// Vertical spacing between lines.
    package static let lineGap: CGFloat = 2
    /// An editor after chips gets enough room to finish the next token.
    private static let minimumEditorWidth: CGFloat = 80
    /// Space the native editor needs beyond its typed text.
    private static let editorPadding: CGFloat = 12

    /// The same flow result determines the live editor frame and the wrapped field's measured height. The editor keeps
    /// `editorHeight`, the native single-line height of its font, centred in its token row: a shorter frame makes AppKit
    /// scroll the editing text away from where the resting placeholder draws.
    package static func arrange(
        chipWidths: [CGFloat], editorTextWidth: CGFloat, editorHeight: CGFloat, in width: CGFloat,
        rowHeight: CGFloat = height
    ) -> (chips: [CGRect], field: CGRect, height: CGFloat) {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var frames: [CGRect] = []
        for chip in chipWidths {
            if x > 0, x + chip > width {
                x = 0
                y += rowHeight + lineGap
            }
            frames.append(CGRect(x: x, y: y, width: min(chip, width), height: rowHeight))
            x += chip + gap
        }
        let wanted = max(chipWidths.isEmpty ? width : minimumEditorWidth, editorTextWidth + editorPadding)
        if x > 0, x + wanted > width {
            x = 0
            y += rowHeight + lineGap
        }
        let line = min(editorHeight, rowHeight)
        let field = CGRect(x: x, y: y + (rowHeight - line) / 2, width: max(width - x, line), height: line)
        return (frames, field, y + rowHeight)
    }

    /// Converts the measured field height to a visible line count.
    package static func lines(for fieldHeight: CGFloat, rowHeight: CGFloat = height) -> Int {
        Int(((fieldHeight + lineGap) / (rowHeight + lineGap)).rounded())
    }
}
