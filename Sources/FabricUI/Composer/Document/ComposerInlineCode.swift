internal import AppKit
internal import FabricComponents
internal import FabricRichText

/// Matches the message chip's dimensions. These attributes are for TextKit's layout copy only, so they never
/// participate in typing, undo, drafts, or the message body.
@MainActor
final class ComposerInlineCode: NSObject, NSTextContentStorageDelegate {
    /// The inset on each horizontal side, inside the border.
    static let horizontalPadding = ComposerDocumentMark.inlineHorizontalInset
    /// The inset above the code, inside the border.
    static let topPadding = ComposerDocumentMark.inlineTopInset
    /// The inset below the code, inside the border.
    static let bottomPadding = ComposerDocumentMark.inlineBottomInset
    /// The thickness of the chip's edge.
    static let border = ComposerDocumentMark.inlineBorder

    /// One point of clearance beyond the border keeps a neighbouring insertion point clear.
    static let edgeAdvance = horizontalPadding + border + 1
    /// Extra line height for the padding, border, and clearance between stacked chips.
    static let lineAdvance = topPadding + bottomPadding + 2 * border + 2

    /// The field's fonts and paragraph styles.
    private let typography: ComposerTypography

    /// Supplies padded layout using the field's current typography.
    init(typography: ComposerTypography) {
        self.typography = typography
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

    /// At a soft wrap the line margins supply the chip edges. Within a line the extra advance belongs to
    /// the grapheme immediately before each transition, so TextKit accounts for it when choosing a break.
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
        style.firstLineHeadIndent += Self.edgeAdvance
        style.headIndent += Self.edgeAdvance
        style.tailIndent -= Self.edgeAdvance
        style.minimumLineHeight += Self.lineAdvance
        style.maximumLineHeight += Self.lineAdvance
        layout.addAttribute(.paragraphStyle, value: style, range: whole)
        let lineHeight = typography.lineHeight(of: block?.block) + Self.lineAdvance
        for run in ComposerRuns.runs(of: piece) {
            let font = typography.font(for: run.format, in: run.paragraph?.block)
            layout.addAttribute(.baselineOffset, value: ComposerTypography.centring(font, inLine: lineHeight), range: run.range)
        }

        let characters = piece.string as NSString
        for span in spans {
            // TextKit centres the leading boundary's caret in the preceding character's kern.
            let edges = [(span.location, 2 * Self.edgeAdvance), (NSMaxRange(span), Self.edgeAdvance)]
            for (boundary, advance) in edges where boundary > 0 && boundary < NSMaxRange(paragraph) {
                let cluster = characters.rangeOfComposedCharacterSequence(at: boundary - 1)
                layout.addAttribute(.kern, value: advance, range: cluster)
            }
        }
        return NSTextParagraph(attributedString: layout)
    }
}
