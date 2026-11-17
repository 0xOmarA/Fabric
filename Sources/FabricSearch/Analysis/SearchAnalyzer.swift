package import FabricCore
internal import Foundation

/// Turns a message's text into index tokens and a typed term into what may match it (search spec M1 to M14, O7;
/// search-engine-options 4.7, item 2), as the search file's contract (`IndexTokens.swift`, `SearchTextColumns`) wants
/// them. Pure functions over the system's word splitter and a `WordForms`: the same text gives the same tokens in the
/// same order on any thread.
///
/// A document's tokens: positions run 0, 1, 2… with no gap, each word of the system's splitter and each Chinese or
/// Japanese character taking one; at each position the written word comes first, then:
/// - its accented spelling where it has accents (`.accented`, M18);
/// - its system word form where the data knows the word and the form differs (`.form`, M12);
/// - a number with group separators without them (`.number`, M3);
/// - for a word inside a compound joined by `_ - . / : @ # + '`, a part mark beside it (`.part`, M2, M11), so the
///   compound is the phrase of its words and each word alone grades as a part;
/// - the parts of a camelCase word as part marks (`.part`, M2, O7); letters and digits stay together;
/// - the beginnings of a Korean word of three or more syllables, from two syllables, as part marks (M22);
/// - for Chinese and Japanese, each character (`.cjkCharacter`) and the pair it starts (`.cjkPair`) (M20).
/// No token is empty or holds U+001D or U+001F.
///
/// ```swift
/// let analyzer = SearchAnalyzer(forms: SystemWordForms())
/// analyzer.document("Searching PR-1234")
/// // 0 word "searching", 0 form "search", 1 word "pr", 1 part "pr", 2 word "1234", 2 part "1234"
/// analyzer.term("search", beginning: false).alternatives
/// // word "search" folded, form "search" form, part "search" part
/// ```
package struct SearchAnalyzer: SearchAnalyzing {
    /// The revision of these rules: raise it whenever `document(_:)` gives other tokens for some text.
    static let fabricRevision: Int64 = 1
    /// The fewest letters a word's beginning matches from (M15, M16, M17).
    static let shortestBeginning = 3
    /// The longest beginning of a Korean word indexed, in syllables (M22).
    static let longestHangulBeginning = 8

    /// Where the words' forms come from.
    private let forms: any WordForms

    /// An analyser over `forms`.
    package init(forms: any WordForms) {
        self.forms = forms
    }

    /// The rules and the system build the tokens come from.
    package var revision: AnalyzerRevision {
        AnalyzerRevision(fabric: Self.fabricRevision, systemBuild: forms.systemBuild)
    }

    /// The index tokens of a message's effective text, in position order.
    package func document(_ text: UserText) -> [IndexToken] {
        document(text.searchCharacters)
    }

    /// What a typed query term may match; `beginning` for `term*` and the suggestions' last term.
    package func term(_ typed: UserText, beginning: Bool) -> AnalyzedTerm {
        term(typed.searchCharacters, beginning: beginning)
    }

    /// The index tokens of `text`, in position order.
    func document(_ text: String) -> [IndexToken] {
        var work = AnalysisWork()
        return document(text, work: &work)
    }

    /// `document(_:)`, counting its steps in `work`.
    func document(_ text: String, work: inout AnalysisWork) -> [IndexToken] {
        let segments = TextSegments(text, work: &work)
        let formsByRange = Self.formsByRange(forms.forms(in: text))
        var tokens: [IndexToken] = []
        tokens.reserveCapacity(Int(segments.positionCount) * 2)
        var emitter = TokenEmitter(tokens: tokens)
        var cache = FoldCache()
        for unit in segments.units {
            switch unit {
            case .compound:
                // A compound is the phrase of its words (each a word with a part mark beside it), not a token.
                continue
            case .word(let position, let range, let inCompound):
                let word = text[range]
                let folded = cache.folded(word)
                emitter.emit(position, .word, folded)
                emitter.emit(position, .accented, cache.accented(word), unless: folded)
                if let form = formsByRange[range] {
                    emitter.emit(position, .form, cache.folded(form[...]), unless: folded)
                }
                if let number = AnalysisFolding.groupedNumber(word) {
                    emitter.emit(position, .number, number)
                }
                if inCompound {
                    emitter.emit(position, .part, folded)
                }
                for part in CamelCase.parts(of: word) {
                    emitter.emit(position, .part, cache.folded(part), unless: folded)
                }
                for beginning in Self.hangulBeginnings(of: folded) {
                    emitter.emit(position, .part, String(beginning))
                }
            case .hanOrKana(let position, let characters):
                for (offset, character) in characters.enumerated() {
                    let at = position.addingReportingOverflow(Int32(clamping: offset))
                    let place = at.overflow ? Int32.max : at.partialValue
                    emitter.emit(place, .cjkCharacter, character)
                    if offset + 1 < characters.count {
                        emitter.emit(place, .cjkPair, character + characters[offset + 1])
                    }
                }
            }
        }
        work.count(emitter.tokens.count)
        return Self.dense(emitter.tokens)
    }

    /// `tokens` with their positions renumbered 0, 1, 2… in order, so a position whose word folded to nothing (a lone
    /// combining mark) leaves no gap: the search file refuses one (`positionsNotDense`).
    private static func dense(_ tokens: [IndexToken]) -> [IndexToken] {
        var next: Int32 = 0
        var previous: Int32?
        return tokens.map { token in
            if let previous, token.position == previous {
                return IndexToken(position: next - 1, mark: token.mark, text: token.text)
            }
            previous = token.position
            next += 1
            return IndexToken(position: next - 1, mark: token.mark, text: token.text)
        }
    }

    /// What a typed term may match. `beginning` asks for words that begin with the term too, from its third letter
    /// (M15 for `term*`, M16 for the last term while typing); one or two letters never match a beginning (M17). A term of
    /// one word is its alternatives; a compound, several words, or Chinese or Japanese of three characters or more is
    /// the phrase of its parts (M9, M20); two Chinese or Japanese characters are their pair.
    func term(_ typed: String, beginning: Bool) -> AnalyzedTerm {
        var work = AnalysisWork()
        let segments = TextSegments(typed, work: &work)
        let formsByRange = Self.formsByRange(forms.forms(in: typed))
        var elements: [[TermAlternative]] = []
        for unit in segments.units {
            switch unit {
            case .compound:
                continue
            case .word(_, let range, _):
                elements.append(Self.wordAlternatives(typed[range], form: formsByRange[range], beginning: beginning))
            case .hanOrKana(_, let characters):
                elements.append(contentsOf: Self.hanOrKanaElements(characters))
            }
        }
        elements.removeAll { $0.isEmpty }
        if elements.count == 1 {
            return AnalyzedTerm(alternatives: elements[0], parts: [])
        }
        if elements.count == 2, elements[0].first?.token.mark == .cjkPair, elements[1].first?.token.mark == .cjkCharacter,
            segments.units.count == 1
        {
            return AnalyzedTerm(alternatives: elements[0], parts: [])
        }
        return AnalyzedTerm(alternatives: [], parts: elements)
    }

    /// One alternative: the token to look for, whether its beginning is enough, and the grade it earns.
    private static func alternative(_ text: String, _ mark: TokenMark, _ grade: MatchGrade, beginning: Bool = false) -> TermAlternative {
        TermAlternative(token: IndexToken(position: 0, mark: mark, text: text), beginning: beginning, grade: grade)
    }

    /// The alternatives of one typed word (M3, M9, M11, M12, M15 to M18): as written; its accented spelling; its form
    /// either side (the term as written against a message word's form, the term's own form against a message word or
    /// form); the part mark, which grades a match inside a compound as a part; its digits as a number; and, when asked
    /// and the word has three letters or more, its beginning.
    private static func wordAlternatives(_ word: Substring, form: String?, beginning: Bool) -> [TermAlternative] {
        let folded = AnalysisFolding.folded(word)
        guard !folded.isEmpty else {
            return []
        }
        var alternatives = [alternative(folded, .word, .folded), alternative(folded, .form, .form)]
        let accented = AnalysisFolding.accented(word)
        if accented != folded, !accented.isEmpty {
            alternatives.insert(alternative(accented, .accented, .accented), at: 0)
        }
        if let form {
            let foldedForm = AnalysisFolding.folded(form[...])
            if !foldedForm.isEmpty, foldedForm != folded {
                alternatives.append(alternative(foldedForm, .word, .form))
                alternatives.append(alternative(foldedForm, .form, .form))
            }
        }
        alternatives.append(alternative(folded, .part, .part))
        if let number = AnalysisFolding.groupedNumber(word) {
            alternatives.append(alternative(number, .number, .folded))
            alternatives.append(alternative(number, .word, .folded))
        } else if AnalysisFolding.isDigits(word) {
            alternatives.append(alternative(folded, .number, .folded))
        }
        let letters = folded.unicodeScalars.filter { $0.properties.isAlphabetic }.count
        let isHangul = word.unicodeScalars.allSatisfy { AnalysisScript($0) == .hangul }
        if beginning, letters >= shortestBeginning, !isHangul {
            alternatives.append(alternative(folded, .word, .beginning, beginning: true))
            alternatives.append(alternative(folded, .part, .beginning, beginning: true))
        }
        return merged(alternatives)
    }

    /// A run of Chinese or Japanese characters as phrase elements (M20): each adjacent pair at its first character's
    /// position, and the last character at its own, so the elements stay consecutive; one character alone.
    private static func hanOrKanaElements(_ characters: [String]) -> [[TermAlternative]] {
        characters.indices.map { index in
            if index + 1 < characters.count {
                return [alternative(characters[index] + characters[index + 1], .cjkPair, .folded)]
            }
            return [alternative(characters[index], .cjkCharacter, .folded)]
        }
    }

    /// The beginnings of a folded Korean word of three or more syllables, from two syllables to one short of the word,
    /// at most eight (M22: `학교` finds "학교에서").
    private static func hangulBeginnings(of word: String) -> [Substring] {
        guard let first = word.unicodeScalars.first, AnalysisScript(first) == .hangul, word.count >= 3,
            word.unicodeScalars.allSatisfy({ AnalysisScript($0) == .hangul })
        else {
            return []
        }
        let longest = min(word.count - 1, longestHangulBeginning)
        return (2...longest).map { word.prefix($0) }
    }

    /// Alternatives with each (token, mark, beginning) once, keeping the best grade and the first place.
    private static func merged(_ alternatives: [TermAlternative]) -> [TermAlternative] {
        var best: [AlternativeKey: MatchGrade] = [:]
        var order: [AlternativeKey] = []
        for alternative in alternatives where !alternative.token.text.isEmpty {
            let key = AlternativeKey(token: alternative.token.text, mark: alternative.token.mark, beginning: alternative.beginning)
            if let grade = best[key] {
                best[key] = max(grade, alternative.grade)
            } else {
                best[key] = alternative.grade
                order.append(key)
            }
        }
        return order.compactMap { key in
            best[key].map { alternative(key.token, key.mark, $0, beginning: key.beginning) }
        }
    }

    /// The forms keyed by the range of their word, the first form of a range kept.
    private static func formsByRange(_ forms: [(Range<String.Index>, String)]) -> [Range<String.Index>: String] {
        var byRange: [Range<String.Index>: String] = [:]
        for (range, form) in forms where byRange[range] == nil {
            byRange[range] = form
        }
        return byRange
    }
}

/// An alternative's identity apart from its grade.
private struct AlternativeKey: Hashable {
    /// The token.
    let token: String
    /// Its mark.
    let mark: TokenMark
    /// Whether it asks for a beginning.
    let beginning: Bool
}

/// Collects tokens, leaving out empty text and a token equal to one already at the same position with the same mark.
private struct TokenEmitter {
    /// The tokens so far, in order.
    var tokens: [IndexToken]

    /// Adds a token unless its text is empty, equals `same`, or repeats the last token.
    mutating func emit(_ position: Int32, _ mark: TokenMark, _ text: String, unless same: String? = nil) {
        guard !text.isEmpty, text != same else {
            return
        }
        if let last = tokens.last, last.position == position, last.mark == mark, last.text == text {
            return
        }
        tokens.append(IndexToken(position: position, mark: mark, text: text))
    }

}

/// The folds of one call, each distinct word folded once; the accented spelling made only for a word in a script that
/// carries accents (`AnalysisFolding.mayHaveAccents`), and otherwise the folded word, which the emitter leaves out.
private struct FoldCache {
    /// Each word's folded text.
    private var folds: [Substring: String] = [:]
    /// Each word's accented spelling.
    private var accents: [Substring: String] = [:]

    /// The folded text of `word`, folded once per call.
    mutating func folded(_ word: Substring) -> String {
        if let known = folds[word] {
            return known
        }
        let folded = AnalysisFolding.folded(word)
        folds[word] = folded
        return folded
    }

    /// The accented spelling of `word`, or its folded text when its script carries no accents.
    mutating func accented(_ word: Substring) -> String {
        guard AnalysisFolding.mayHaveAccents(word) else {
            return folded(word)
        }
        if let known = accents[word] {
            return known
        }
        let accented = AnalysisFolding.accented(word)
        accents[word] = accented
        return accented
    }
}

/// The parts of a camelCase or PascalCase word (O7): a break before an upper-case letter that follows a lower-case one,
/// and before the last capital of a run of capitals followed by a lower-case letter ("HTTPServer" gives "HTTP" and
/// "Server"). Letters and digits are never split; a word with one part gives none.
enum CamelCase {
    /// The parts of `word`, or none when it has one.
    static func parts(of word: Substring) -> [Substring] {
        guard word.dropFirst().contains(where: \.isUppercase) else {
            return []
        }
        let characters = Array(word.indices)
        guard characters.count > 1 else {
            return []
        }
        var breaks: [String.Index] = []
        for offset in 1..<characters.count {
            let previous = word[characters[offset - 1]]
            let current = word[characters[offset]]
            let next = offset + 1 < characters.count ? word[characters[offset + 1]] : nil
            if previous.isLowercase, current.isUppercase {
                breaks.append(characters[offset])
            } else if previous.isUppercase, current.isUppercase, let next, next.isLowercase {
                breaks.append(characters[offset])
            }
        }
        guard !breaks.isEmpty else {
            return []
        }
        var parts: [Substring] = []
        var start = word.startIndex
        for cut in breaks {
            parts.append(word[start..<cut])
            start = cut
        }
        parts.append(word[start...])
        return parts
    }
}
