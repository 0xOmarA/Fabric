internal import Foundation

/// The one normalisation of message text and query terms (DC 14.3 "Normalise"): NFKC, then case and diacritic
/// folding without a locale (D17: identical output under `tr_TR`, Law 24), then canonical composition, with
/// every run of whitespace collapsed to one space and the ends trimmed.
///
/// The index, the query plan and the post-filter all go through this function, so a term matches a document
/// exactly when the term's normalised form is a substring of the document's normalised text. The final NFC
/// makes the function idempotent: folding can leave a decomposed sequence that a second NFKC would compose,
/// and a normalised substring must normalise to itself for the substring property to hold
/// (`tokenizerMatchesSubstringSemantics`).
///
/// ```swift
/// SearchNormalizer.normalize("Café\n\tSOCIÉTÉ")   // "cafe societe"
/// ```
enum SearchNormalizer {
    static func words(_ normalized: String) -> [String] {
        normalized.unicodeScalars.split { !ScalarClass($0).isWord }.map { String($0) }
    }

    /// The normalised form of `text`.
    static func normalize(_ text: String) -> String {
        let compatibility = text.precomposedStringWithCompatibilityMapping
        let folded = compatibility.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let composed = folded.precomposedStringWithCanonicalMapping
        var scalars = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in composed.unicodeScalars {
            if scalar.properties.isWhitespace {
                pendingSpace = !scalars.isEmpty
                continue
            }
            if pendingSpace {
                scalars.append(" ")
                pendingSpace = false
            }
            scalars.append(scalar)
        }
        return String(scalars)
    }
}

/// How the tokenizer classifies one Unicode scalar of normalised text (DC 14.3).
enum ScalarClass: Sendable, Equatable {
    /// Han, Hiragana, Katakana or Hangul: part of a word run, and also indexed as unigrams and bigrams.
    case cjk
    /// A letter, number, mark or private-use scalar outside the CJK scripts (FTS5 `unicode61`'s word scalars).
    case word
    /// Anything else: spaces, punctuation, symbols; separates words, still part of trigrams.
    case separator

    init(_ scalar: Unicode.Scalar) {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber,
            .letterNumber, .otherNumber, .nonspacingMark, .spacingMark, .enclosingMark, .privateUse:
            self = Self.isCJK(scalar.value) ? .cjk : .word
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
            .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol,
            .spaceSeparator, .lineSeparator, .paragraphSeparator, .control, .format, .surrogate, .unassigned:
            self = .separator
        @unknown default:
            self = .separator
        }
    }

    /// Whether the scalar is a word scalar of either kind.
    var isWord: Bool {
        switch self {
        case .cjk, .word: true
        case .separator: false
        }
    }

    /// The Han, Hiragana, Katakana and Hangul blocks, after NFKC (which maps half-width Katakana and
    /// compatibility jamo into these ranges).
    private static func isCJK(_ value: UInt32) -> Bool {
        switch value {
        case 0x3040...0x309F,  // Hiragana
            0x30A0...0x30FF, 0x31F0...0x31FF,  // Katakana, phonetic extensions
            0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF,  // Han
            0x1100...0x11FF, 0xA960...0xA97F, 0xAC00...0xD7AF, 0xD7B0...0xD7FF:  // Hangul
            true
        default:
            false
        }
    }
}
