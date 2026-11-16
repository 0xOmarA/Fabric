internal import Foundation

/// The yardstick's own reading of text, used to judge what an engine returned (never to rank): words with their
/// UTF-16 ranges, case and accent folding, and English inflection. It is deliberately simple and written once here,
/// so every rule judges every engine by the same reading.
package enum ReferenceText {
    /// One word of a text: a maximal run of letters, digits and marks.
    package struct Word: Sendable, Hashable {
        /// The folded word.
        package let folded: String
        /// Its range in the text, in UTF-16 code units.
        package let range: MarkedRange
    }

    /// How a text's word relates to a searched word.
    package enum WordMatch: Sendable, Hashable, Comparable {
        /// The same word, or another form of it ("searches" for "search").
        case whole
        /// A longer word that starts with it ("searchlight", "format" for "form").
        case beginning
        /// A longer word that holds it after its first letter ("research", "platform").
        case inside
    }

    /// `text` lower-cased and without accents, locale-free.
    package static func fold(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The words of `text`, in order.
    package static func words(of text: String) -> [Word] {
        var words: [Word] = []
        var current = String.UnicodeScalarView()
        var start = 0
        var offset = 0
        for scalar in text.unicodeScalars {
            let width = scalar.utf16.count
            if isWordScalar(scalar) {
                if current.isEmpty {
                    start = offset
                }
                current.append(scalar)
            } else if !current.isEmpty {
                words.append(Word(folded: fold(String(current)), range: MarkedRange(start: start, length: offset - start)))
                current = String.UnicodeScalarView()
            }
            offset += width
        }
        if !current.isEmpty {
            words.append(Word(folded: fold(String(current)), range: MarkedRange(start: start, length: offset - start)))
        }
        return words
    }

    /// The folded words of a query part (`"Daniel Kim"` gives `["daniel", "kim"]`).
    package static func foldedWords(of text: String) -> [String] {
        words(of: text).map(\.folded)
    }

    /// How `word` (folded) relates to `term` (folded), or nil when it does not hold it.
    package static func match(_ word: String, term: String) -> WordMatch? {
        if word == term || related(word, term) {
            return .whole
        }
        if word.hasPrefix(term) {
            return .beginning
        }
        if word.contains(term) {
            return .inside
        }
        return nil
    }

    /// The best match of `term` among `words`: whole beats beginning beats inside.
    package static func bestMatch(of term: String, in words: [Word]) -> WordMatch? {
        words.compactMap { match($0.folded, term: term) }.min()
    }

    /// Whether two folded words are forms of one English word: they share a lemma (`lemmas`).
    package static func related(_ lhs: String, _ rhs: String) -> Bool {
        !lemmas(of: lhs).isDisjoint(with: lemmas(of: rhs))
    }

    /// The word and every word it could be an inflection of: `-s`, `-es`, `-ies`, `-ed`, `-d`, `-ied`, `-ing`, with a
    /// doubled last consonant undone and a dropped `e` restored ("pinned" → pin, "rated" → rate, "searches" → search).
    package static func lemmas(of word: String) -> Set<String> {
        var result: Set<String> = [word]
        func addBase(_ base: Substring) {
            guard base.count >= 2 else {
                return
            }
            result.insert(String(base))
            result.insert(String(base) + "e")
            if let last = base.last, base.count >= 3, base.dropLast().last == last, !"aeiou".contains(last) {
                result.insert(String(base.dropLast()))
            }
        }
        if word.hasSuffix("ies") || word.hasSuffix("ied") {
            result.insert(String(word.dropLast(3)) + "y")
        }
        if word.hasSuffix("ing") {
            addBase(word.dropLast(3))
        }
        if word.hasSuffix("ed") {
            addBase(word.dropLast(2))
            result.insert(String(word.dropLast(1)))
        }
        if word.hasSuffix("es") {
            result.insert(String(word.dropLast(2)))
        }
        if word.hasSuffix("s"), !word.hasSuffix("ss"), word.count > 2 {
            result.insert(String(word.dropLast(1)))
        }
        return result
    }

    /// Whether `text` holds `phrase` (folded words) as consecutive whole words, exactly.
    package static func holdsPhrase(_ phrase: [String], in words: [Word]) -> Bool {
        guard !phrase.isEmpty, words.count >= phrase.count else {
            return false
        }
        let folded = words.map(\.folded)
        for start in 0...(folded.count - phrase.count) where Array(folded[start..<(start + phrase.count)]) == phrase {
            return true
        }
        return false
    }

    /// The UTF-16 text of `range` in `text`, or nil when the range is outside it.
    package static func substring(_ text: String, _ range: MarkedRange) -> String? {
        let units = Array(text.utf16)
        guard range.start >= 0, range.length > 0, range.end <= units.count else {
            return nil
        }
        return String(decoding: units[range.start..<range.end], as: UTF16.self)
    }

    /// Whether the UTF-16 unit before `offset` in `text` belongs to a word: a mark starting there starts inside one.
    package static func startsInsideWord(_ text: String, at offset: Int) -> Bool {
        guard offset > 0 else {
            return false
        }
        let prefix = String(decoding: Array(text.utf16)[0..<offset], as: UTF16.self)
        guard let last = prefix.unicodeScalars.last else {
            return false
        }
        return isWordScalar(last)
    }

    /// Letters, digits and marks.
    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber,
            .otherNumber, .nonspacingMark, .spacingMark, .enclosingMark:
            true
        default:
            false
        }
    }
}
