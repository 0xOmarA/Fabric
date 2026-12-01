/// The base direction of a paragraph (ES 1.7.5: paragraphs use natural base direction detected per paragraph,
/// RENDER-09).
package enum TextDirection: Hashable, Sendable {
    /// Left to right: lines start at the leading indent on the left.
    case leftToRight
    /// Right to left: lines are flush right and indents apply on the right.
    case rightToLeft

    /// The direction the first strong character of `scalars` gives, or `nil` when it has none yet.
    ///
    /// This is rule P2 of the Unicode bidirectional algorithm (UAX #9) with the strong classes approximated by
    /// script blocks: Hebrew, Arabic, Syriac, Thaana, NKo, Samaritan, Mandaic and their presentation forms and
    /// supplementary blocks are right to left; any other alphabetic or ideographic character is left to right;
    /// digits, punctuation, symbols and whitespace are neutral. The builder feeds each paragraph's text through
    /// this as it appends it, so the direction costs no second pass, and Core Text receives the same direction
    /// explicitly. The host may choose a different edge for the shaped paragraph.
    static func strongDirection(of scalars: String.UnicodeScalarView) -> TextDirection? {
        scalars.first(where: \.properties.isAlphabetic).map { scalar in
            rightToLeftRanges.contains(where: { $0.contains(scalar.value) }) ? .rightToLeft : .leftToRight
        }
    }

    /// The blocks whose letters are strong right-to-left characters (bidi classes R and AL).
    private static let rightToLeftRanges: [ClosedRange<UInt32>] = [
        0x0590...0x08FF,
        0xFB1D...0xFDFF,
        0xFE70...0xFEFF,
        0x10800...0x10FFF,
        0x1E800...0x1EFFF,
    ]
}
