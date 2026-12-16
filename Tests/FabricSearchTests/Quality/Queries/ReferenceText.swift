internal import Foundation

/// Label planted messages independently of the search analyzer.
enum ReferenceText {
    /// How a text's word relates to a searched word.
    enum WordMatch: Sendable, Hashable, Comparable {
        /// The same word, or another form of it ("searches" for "search").
        case whole
        /// A longer word that starts with it ("searchlight", "format" for "form").
        case beginning
        /// A longer word that holds it after its first letter ("research", "platform").
        case inside
    }

    /// `text` lower-cased and without accents, locale-free.
    static func fold(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    static func foldedWords(of text: String) -> [String] {
        text.unicodeScalars.split { !isWordScalar($0) }.map { fold(String($0)) }
    }

    /// How `word` (folded) relates to `term` (folded), or nil when it does not hold it.
    static func match(_ word: String, term: String) -> WordMatch? {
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
    static func bestMatch(of term: String, in words: [String]) -> WordMatch? {
        words.compactMap { match($0, term: term) }.min()
    }

    /// Whether two folded words are forms of one English word: they share a lemma (`lemmas`).
    static func related(_ lhs: String, _ rhs: String) -> Bool {
        !lemmas(of: lhs).isDisjoint(with: lemmas(of: rhs))
    }

    /// The word and every word it could be an inflection of: `-s`, `-es`, `-ies`, `-ed`, `-d`, `-ied`, `-ing`, with a
    /// doubled last consonant undone and a dropped `e` restored ("pinned" → pin, "rated" → rate, "searches" → search).
    static func lemmas(of word: String) -> Set<String> {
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
    static func holdsPhrase(_ phrase: [String], in words: [String]) -> Bool {
        guard !phrase.isEmpty, words.count >= phrase.count else {
            return false
        }
        return (0...(words.count - phrase.count)).contains { words[$0...].starts(with: phrase) }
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
