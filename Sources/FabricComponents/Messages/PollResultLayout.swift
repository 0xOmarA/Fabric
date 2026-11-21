package import AppKit

/// The spacing of a C44 poll answer and its results.
nonisolated package enum PollResultSpacing {
    /// Minimum answer height and the height of its result band when the label wraps.
    package static let pitch: CGFloat = 32
    /// The option's outline and keyboard ring radius.
    package static let optionRadius: CGFloat = 6
    /// The inset before and after a row's labels and results.
    package static let inset: CGFloat = 8
    /// A voter's avatar and the selection slot's sides.
    package static let portrait: CGFloat = 16
    /// The gap between voter portraits.
    package static let faceGap: CGFloat = 4
    /// The gap from the last portrait to the count.
    package static let countGap: CGFloat = 6
    /// The winner mark's box and a small margin before it.
    package static let winnerWidth: CGFloat = portrait + faceGap
}

/// Fits an answer beside its results when space permits, or above them as a wrapped label.
nonisolated package struct PollResultLayout {
    /// The answer's words, in row-local coordinates.
    package let label: CGRect
    /// The prepared lines of the answer, retained in reading order.
    package let words: [String]
    /// The measured height of one answer line.
    private let lineHeight: CGFloat
    /// The center line of the option's marks, portraits and count.
    package let marksMidY: CGFloat
    /// The whole answer's height.
    package let height: CGFloat

    /// Measures both the answer and the result column before reserving height.
    package init(
        text: String, font: NSFont, width: CGFloat, ornaments: CGFloat, showsChoice: Bool, winner: Bool, preservesLabel: Bool
    ) {
        let inset = PollResultSpacing.inset
        let leading = inset + (showsChoice ? PollResultSpacing.portrait + inset : 0)
        let marked = winner ? PollResultSpacing.winnerWidth : 0
        lineHeight = ceil(font.ascender - font.descender) + 1
        let ideal = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 1
        let remaining = max(width - 2 * inset - ornaments - leading - marked, 0)
        if preservesLabel, ideal > remaining {
            let column = max(width - 2 * inset, 1)
            words = Self.wrapped(text, font: font, width: column)
            let labelHeight = CGFloat(max(words.count, 1)) * lineHeight
            label = CGRect(x: inset, y: inset, width: column, height: labelHeight)
            height = label.maxY + PollResultSpacing.pitch
            marksMidY = label.maxY + PollResultSpacing.pitch / 2
        } else {
            words = [text]
            height = PollResultSpacing.pitch
            marksMidY = height / 2
            label = CGRect(x: leading, y: marksMidY - lineHeight / 2, width: min(ideal, remaining), height: lineHeight)
        }
    }

    /// The prepared frame of one line of the answer.
    package func frame(ofLine index: Int) -> CGRect {
        CGRect(x: label.minX, y: label.minY + CGFloat(index) * lineHeight, width: label.width, height: lineHeight)
    }

    /// Wraps with the same font used to paint the answer. A long single word can wrap at a grapheme.
    private static func wrapped(_ text: String, font: NSFont, width: CGFloat) -> [String] {
        let source = text as NSString
        let typesetter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        var lines: [String] = []
        var start = 0
        while start < source.length {
            let proposed = CTTypesetterSuggestLineBreak(typesetter, start, Double(max(width - 2, 1)))
            let count = proposed > 0 ? proposed : source.rangeOfComposedCharacterSequence(at: start).length
            let words = source.substring(with: NSRange(location: start, length: count))
            lines.append(words.trimmingCharacters(in: .whitespacesAndNewlines))
            start += count
        }
        return lines
    }
}
