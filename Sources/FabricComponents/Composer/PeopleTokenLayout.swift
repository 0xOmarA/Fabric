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
    /// An editor after chips gets enough room to finish the next token.
    private static let minimumEditorWidth: CGFloat = 80
    /// Space the native editor needs beyond its typed text.
    private static let editorPadding: CGFloat = 12

    /// The same flow result determines the live editor frame and the wrapped field's measured height. The editor is
    /// as tall as its font's line (`line.height`, `SetupEditorLine.height(of:)`) and its top is where `line.top` puts a
    /// line whose middle is its chip row's (`SetupEditorLine.top(of:secure:middle:)`): the typed
    /// text, the placeholder and the insertion point sit in the middle of the row (the owner's report 16 of
    /// 2026-11-22: they sat above it).
    package static func arrange(
        chipWidths: [CGFloat], editorTextWidth: CGFloat, in width: CGFloat, line: (height: CGFloat, top: (CGFloat) -> CGFloat)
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
        let top = line.top(y + height / 2)
        let field = CGRect(x: x, y: top, width: max(width - x, line.height), height: line.height)
        return (frames, field, y + height)
    }

    /// Converts the measured field height to a visible line count.
    package static func lines(for fieldHeight: CGFloat) -> Int {
        Int(((fieldHeight + lineGap) / (height + lineGap)).rounded())
    }
}
