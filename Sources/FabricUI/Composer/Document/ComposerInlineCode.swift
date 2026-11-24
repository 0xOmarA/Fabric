internal import AppKit
internal import FabricRichText
internal import FabricTextLayout

/// Matches the message chip's dimensions. These attributes are for TextKit's layout copy only, so they never
/// participate in typing, undo, drafts, or the message body.
@MainActor
final class ComposerInlineCode: NSObject, NSTextContentStorageDelegate {
    /// The inset on each horizontal side, inside the border.
    static let horizontalPadding = CGFloat(InlineCodeLayout.horizontalPadding)
    /// The inset above the code, inside the border.
    static let topPadding = CGFloat(InlineCodeLayout.topPadding)
    /// The inset below the code, inside the border.
    static let bottomPadding = CGFloat(InlineCodeLayout.bottomPadding)
    /// The thickness of the chip's edge.
    static let border = CGFloat(InlineCodeLayout.border)

    /// The clearance that keeps a stacked chip outside this chip's edge.
    private static let clearance = CGFloat(InlineCodeLayout.lineClearance)
    /// The width a chip adds on each side of its code, the sent message's (`InlineCodeLayout.advance`): the chip's edge
    /// meets the text beside it, as in the transcript.
    static let edgeAdvance = CGFloat(InlineCodeLayout.advance)
    /// Extra line height for the padding, border, and clearance between stacked chips.
    static let lineAdvance = topPadding + bottomPadding + 2 * (border + clearance)

    /// The field's fonts and paragraph styles.
    private let typography: ComposerTypography

    /// Supplies padded layout using the field's current typography.
    init(typography: ComposerTypography) {
        self.typography = typography
    }

    /// Where the glyph of the character at `offset` of the document starts, in text container coordinates. TextKit 2's
    /// segments and caret put a kerned boundary in the middle of its kern, half a chip side away from the code, so the
    /// line's place comes from the segment of its first character (no kern before it) and the glyph's place in the line
    /// from Core Text over the line's own laid-out text, kerns included (`CodeType.glyphStarts(of:)`).
    static func glyphStart(at offset: Int, layout: NSTextLayoutManager, content: NSTextContentStorage) -> CGFloat? {
        guard let location = content.location(content.documentRange.location, offsetBy: offset),
            let fragment = layout.textLayoutFragment(for: location)
        else {
            return nil
        }
        /// The offset of the fragment's paragraph in the document.
        let paragraph = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        /// The offset inside the paragraph, the line fragments' coordinates.
        let local = offset - paragraph
        guard let line = fragment.textLineFragments.first(where: { NSLocationInRange(local, $0.characterRange) }),
            let lineStart = content.location(fragment.rangeInElement.location, offsetBy: line.characterRange.location),
            let lineEnd = content.location(lineStart, offsetBy: 1), let first = NSTextRange(location: lineStart, end: lineEnd)
        else {
            return nil
        }
        var origin: CGFloat?
        layout.enumerateTextSegments(in: first, type: .standard, options: []) { _, frame, _, _ in
            origin = frame.minX
            return false
        }
        let starts = CodeType.glyphStarts(of: line.attributedString.attributedSubstring(from: line.characterRange))
        guard let origin, let start = starts[local - line.characterRange.location] else {
            return nil
        }
        return origin + CGFloat(start)
    }

    /// Contiguous code spans, including code whose other inline styles change inside the chip.
    static func ranges(in text: NSAttributedString, paragraph: NSRange) -> [NSRange] {
        var ranges: [NSRange] = []
        for run in ComposerRuns.runs(of: text, in: paragraph) where run.format.styles.contains(.code) {
            if case .codeBlock = run.paragraph?.block { continue }
            if let last = ranges.last, NSMaxRange(last) == run.range.location {
                ranges[ranges.count - 1].length += run.range.length
            } else {
                ranges.append(run.range)
            }
        }
        return ranges
    }

    /// Within a line the chip's side is a kern on the grapheme before each edge, so TextKit counts it when choosing a
    /// break and the code stands where the sent message puts it. A paragraph that starts with code starts its first line
    /// one side further in, as the sent message's opening spacer does. No other line moves: where a wrap meets a chip,
    /// the chip is drawn flush with the text column (`ComposerBlockDecorations`).
    func textContentStorage(_ storage: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        guard let source = storage.textStorage, range.length > 0 else { return nil }
        let piece = source.attributedSubstring(from: range)
        let separatorLength = piece.string.last.flatMap { $0.isNewline ? $0.utf16.count : nil } ?? 0
        let paragraph = NSRange(location: 0, length: piece.length - separatorLength)
        let spans = Self.ranges(in: piece, paragraph: paragraph)
        guard !spans.isEmpty else { return nil }

        let layout = NSMutableAttributedString(attributedString: piece)
        let whole = NSRange(location: 0, length: layout.length)
        let start = NSRange(location: 0, length: 1)
        let block = ComposerRuns.paragraph(of: piece, at: 0)
        let original = piece.rulerAttributes(in: start)[.paragraphStyle] as? NSParagraphStyle ?? typography.paragraphStyle(for: block)
        let style = NSMutableParagraphStyle()
        style.setParagraphStyle(original)
        if spans.first?.location == 0 {
            style.firstLineHeadIndent += Self.edgeAdvance
        }
        // Half the chip's room above the glyphs (the fixed height), half below (the spacing), so the text stays in the
        // middle of its taller row with no baseline offset, which would make TextKit 2 drop the fixed height.
        style.minimumLineHeight += Self.lineAdvance / 2
        style.maximumLineHeight += Self.lineAdvance / 2
        style.lineSpacing += Self.lineAdvance / 2
        layout.addAttribute(.paragraphStyle, value: style, range: whole)

        let characters = piece.string as NSString
        for span in spans {
            for boundary in [span.location, NSMaxRange(span)] where boundary > 0 && boundary < NSMaxRange(paragraph) {
                let cluster = characters.rangeOfComposedCharacterSequence(at: boundary - 1)
                layout.addAttribute(.kern, value: Self.edgeAdvance, range: cluster)
            }
        }
        return NSTextParagraph(attributedString: layout)
    }
}
