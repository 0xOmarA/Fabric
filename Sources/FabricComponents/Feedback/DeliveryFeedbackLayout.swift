package import AppKit

/// The transcript reserves exactly the same delivery footer that it draws.
nonisolated package struct DeliveryFeedbackLayout {
    /// The pitch of a status line or its wrapped actions.
    package static let lineHeight: CGFloat = 16
    /// The measured face of the failure mark.
    package static let glyphSize: CGFloat = 16
    /// The mark sits in an 18 pt frame.
    private static let glyphHeight: CGFloat = 18
    /// The divider between two actions in a single line.
    package static let divider = "·"
    /// Clearance between the sentence and a trailing action.
    private static let actionGap: CGFloat = 8
    /// Clearance on each side of an action divider.
    private static let dividerGap: CGFloat = 5
    /// The text field reserves an extra point for its final character.
    private static let textAllowance: CGFloat = 1
    /// The native link's width includes two points beyond its ink.
    private static let actionAllowance: CGFloat = 2
    /// The sentence sits slightly above the status slot's top.
    private static let wordsRise: CGFloat = 1
    /// The native controls align by their baseline.
    private static let actionRise: CGFloat = 2.5
    /// The text and controls use their slight overhang inside the row's outer padding.
    private static let lineOverhang: CGFloat = 2

    /// The most lines the sentence takes; a longer one ends at the third line's tail.
    package static let maximumLines = 3

    /// One drawn line of the sentence.
    package struct WordLine: Equatable {
        /// The words of the line.
        package let text: String
        /// The line's frame, before the row supplies the block's origin.
        package let frame: CGRect
    }

    /// The whole status-and-actions block above the row's bottom padding.
    package let height: CGFloat
    /// The sentence's first line's frame, before the row supplies the block's origin.
    package let words: CGRect
    /// Every line of the sentence, the first at `words`: the sentence beside its actions when the whole of it fits there,
    /// else wrapped at its spaces over the full width with the actions on the lines below it (C-113: a narrow thread cut
    /// the server's reason short beside Delete).
    package let lines: [WordLine]
    /// The supported remedy, where present.
    package let remedy: CGRect?
    /// The Delete command, where present.
    package let delete: CGRect?
    /// The dot between two actions on one line.
    package let dot: CGRect?

    /// Shows the whole sentence, beside the actions when it fits there and wrapped above them when it does not, and relays
    /// the full set of supported actions onto separate lines where one line cannot hold both.
    package init(text: String, font: NSFont, dividerFont: NSFont, width: CGFloat, remedy: String? = nil, delete: String? = nil) {
        let fixWidth = Self.actionWidth(remedy, font: font, width: width)
        let deleteWidth = Self.actionWidth(delete, font: font, width: width)
        let dotWidth = fixWidth > 0 && deleteWidth > 0 ? Self.measure(Self.divider, font: dividerFont) + Self.textAllowance : 0
        let separator = dotWidth > 0 ? dotWidth + 2 * Self.dividerGap : 0
        let occupied = fixWidth + deleteWidth + separator
        let whole = Self.measure(text, font: font) + Self.textAllowance
        let beside = occupied > 0 && whole + Self.actionGap + occupied <= width
        let sentence = beside || whole <= width ? [text] : Self.fitted(TranscriptNoticeLayout.wrappedWords(text, font: font, width: width))
        let wraps = occupied > 0 && !beside
        let separates = wraps && occupied > width
        let sentenceHeight = CGFloat(sentence.count) * Self.lineHeight
        let actionX = wraps ? 0 : whole + Self.actionGap
        let actionY = wraps ? sentenceHeight : 0
        let deleteX = separates ? 0 : actionX + fixWidth + separator
        let deleteY = separates ? actionY + Self.lineHeight : actionY

        height = occupied > 0 ? deleteY + Self.lineHeight : sentenceHeight
        lines = sentence.enumerated().map { index, line in
            let lineWidth = min(Self.measure(line, font: font) + Self.textAllowance, width)
            return WordLine(
                text: line, frame: CGRect(x: 0, y: CGFloat(index) * Self.lineHeight - Self.wordsRise, width: lineWidth, height: Self.lineHeight + Self.lineOverhang))
        }
        words = lines.first?.frame ?? CGRect(x: 0, y: -Self.wordsRise, width: 0, height: Self.lineHeight + Self.lineOverhang)
        self.remedy = remedy.map { _ in Self.control(x: actionX, y: actionY, width: fixWidth) }
        self.delete = deleteWidth > 0 ? Self.control(x: deleteX, y: deleteY, width: deleteWidth) : nil
        dot = dotWidth > 0 && !separates
            ? CGRect(x: actionX + fixWidth + Self.dividerGap, y: actionY, width: dotWidth, height: Self.lineHeight) : nil
    }

    /// Aligns the failure mark with the first line in the avatar column.
    package static func glyph(in slot: CGRect) -> CGRect {
        CGRect(x: slot.minX, y: slot.midY - glyphHeight / 2, width: slot.width, height: glyphHeight)
    }

    /// Keeps the existing hit region and baseline in every placement.
    private static func control(x: CGFloat, y: CGFloat, width: CGFloat) -> CGRect {
        CGRect(x: x, y: y - actionRise, width: width, height: lineHeight + lineOverhang)
    }

    /// An action in a narrow column can use the full width.
    private static func actionWidth(_ title: String?, font: NSFont, width: CGFloat) -> CGFloat {
        title.map { min(measure($0, font: font) + actionAllowance, width) } ?? 0
    }

    /// The wrapped lines, at most `maximumLines`: the words past the last line join it, which draws cut at its tail.
    private static func fitted(_ wrapped: [String]) -> [String] {
        guard wrapped.count > maximumLines else {
            return wrapped
        }
        return Array(wrapped.prefix(maximumLines - 1)) + [wrapped.dropFirst(maximumLines - 1).joined(separator: " ")]
    }

    /// Measures a string in the native font that will draw it.
    private static func measure(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}
