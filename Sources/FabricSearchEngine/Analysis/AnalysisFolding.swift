internal import Foundation

/// How a word's text becomes token text (search spec M3, M6, M18, M19), locale-independent (Law 24).
///
/// ```swift
/// AnalysisFolding.folded("Café")     // "cafe"
/// AnalysisFolding.accented("Café")   // "café"
/// AnalysisFolding.folded("👍🏽")      // "👍"
/// AnalysisFolding.groupedNumber("1,000")   // "1000"
/// ```
enum AnalysisFolding {
    /// Compatibility forms, emoji skin tones and presentation selectors removed, case and accents folded (M6, M18,
    /// M19); dotless ı folds to i and ß to ss.
    static func folded(_ text: Substring) -> String {
        if text.utf8.allSatisfy({ (0x20..<0x7F).contains($0) }) {
            return text.lowercased()
        }
        let base = withoutEmojiModifiers(text.precomposedStringWithCompatibilityMapping)
        let folded = base.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return String(String.UnicodeScalarView(folded.precomposedStringWithCanonicalMapping.unicodeScalars.map(dotlessFolded)))
    }

    /// As `folded`, with accents kept: the accented spelling of M18.
    static func accented(_ text: Substring) -> String {
        let base = withoutEmojiModifiers(text.precomposedStringWithCompatibilityMapping)
        return base.folding(options: [.caseInsensitive], locale: nil).precomposedStringWithCanonicalMapping
    }

    /// Whether `text` holds a scalar that folding could strip an accent or a mark from: Latin beyond ASCII, Greek,
    /// Cyrillic, Vietnamese, combining marks, and dotless ı. A word in any other script has no accented spelling (M18).
    static func mayHaveAccents(_ text: Substring) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x00C0...0x024F, 0x0300...0x036F, 0x0370...0x04FF, 0x1AB0...0x1AFF, 0x1DC0...0x1DFF, 0x1E00...0x1EFF,
                0x20D0...0x20FF, 0xFE20...0xFE2F:
                true
            default:
                false
            }
        }
    }

    /// Whether `text` folds to nothing: it holds only emoji modifiers, variation selectors, format and control
    /// characters and white space. Decided from the scalars, without folding.
    static func foldsToNothing(_ text: Substring) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            if isEmojiModifier(scalar) || (0xFE00...0xFE0F).contains(scalar.value) || scalar.properties.isWhitespace {
                return true
            }
            switch scalar.properties.generalCategory {
            case .format, .control:
                return true
            default:
                return false
            }
        }
    }

    /// The digits of a number written with group separators ("1,000", "1'000", "12,345,678"), or nil when `text` is not
    /// such a number (M3). Groups after the first are three digits; a full stop is a decimal point and is not a
    /// separator.
    static func groupedNumber(_ text: Substring) -> String? {
        guard let first = text.first, first.isASCIIDigit else {
            return nil
        }
        let separators: Set<Character> = [",", "'", "\u{2019}"]
        var groups: [Substring] = []
        var current = text.startIndex
        var sawSeparator = false
        for index in text.indices where separators.contains(text[index]) {
            groups.append(text[current..<index])
            current = text.index(after: index)
            sawSeparator = true
        }
        groups.append(text[current...])
        guard sawSeparator, let first = groups.first, (1...3).contains(first.count),
            groups.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCIIDigit) }),
            groups.dropFirst().allSatisfy({ $0.count == 3 })
        else {
            return nil
        }
        return groups.joined()
    }

    /// Whether `text` is all ASCII digits (a plain number, M3).
    static func isDigits(_ text: Substring) -> Bool {
        !text.isEmpty && text.allSatisfy(\.isASCIIDigit)
    }

    /// `text` without emoji skin-tone modifiers (U+1F3FB to U+1F3FF), presentation selectors (U+FE0F) (M6) and control
    /// characters (the search file's separators U+001D and U+001F among them, which no token may hold).
    private static func withoutEmojiModifiers(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isRemoved) else {
            return text
        }
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { !isRemoved($0) }))
    }

    /// Whether `scalar` is a skin-tone modifier or the emoji presentation selector.
    private static func isEmojiModifier(_ scalar: Unicode.Scalar) -> Bool {
        (0x1F3FB...0x1F3FF).contains(scalar.value) || scalar.value == 0xFE0F
    }

    /// Whether folding removes `scalar`: an emoji modifier or a control character.
    private static func isRemoved(_ scalar: Unicode.Scalar) -> Bool {
        isEmojiModifier(scalar) || scalar.properties.generalCategory == .control
    }

    /// Dotless ı as i; any other scalar as it is.
    private static func dotlessFolded(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        scalar.value == 0x0131 ? "i" : scalar
    }
}

/// The scripts the analyser treats apart (M20, M22).
enum AnalysisScript: Equatable {
    /// Han, Hiragana or Katakana: matched by character sequence (M20).
    case hanOrKana
    /// Hangul: words whose beginnings match (M22).
    case hangul
    /// Anything else.
    case other

    /// The script of `scalar`, after compatibility mapping (half-width Katakana and compatibility jamo map into these
    /// ranges).
    init(_ scalar: Unicode.Scalar) {
        switch scalar.value {
        case 0x3040...0x309F, 0x30A0...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
            0x20000...0x323AF, 0xFF66...0xFF9F:
            self = .hanOrKana
        case 0x1100...0x11FF, 0x3130...0x318F, 0xA960...0xA97F, 0xAC00...0xD7AF, 0xD7B0...0xD7FF:
            self = .hangul
        default:
            self = .other
        }
    }
}

/// The digit test the number rules use.
extension Character {
    /// Whether the character is one of the ASCII digits 0 to 9.
    fileprivate var isASCIIDigit: Bool { isASCII && isWholeNumber }
}
