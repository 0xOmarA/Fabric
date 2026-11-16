internal import Foundation

/// Turns a message's text into index tokens and a typed term into what may match it (search spec M1 to M14, O7;
/// search-engine-options 4.7, item 2). Pure functions over the system's word splitter and a `WordForms`: the same
/// text gives the same tokens in the same order on any thread.
///
/// A document's tokens, at each word's position:
/// - the word as written, folded (`.word`); for a word inside a compound, `.part` instead (M11);
/// - its accented spelling where it has accents (`.accented`, M18);
/// - its system word form where the data knows the word and the form differs (`.form`, M12);
/// - a number with group separators without them (`.number`, M3);
/// - the parts of a camelCase word, at the word's own position (`.part`, M2, O7); letters and digits stay together;
/// - the beginnings of a Korean word of three or more syllables, from two syllables (`.part`, M22);
/// - a compound as a whole at its first part's position (`.word`, M2), each part at its own word's position;
/// - for Chinese and Japanese, each character and each adjacent pair, one position per character (M20).
///
/// ```swift
/// let analyzer = SearchAnalyzer(forms: SystemWordForms())
/// analyzer.document("Searching PR-1234")
/// // word "searching" 0, form "search" 0, word "pr-1234" 1, part "pr" 1, part "1234" 2
/// analyzer.term("search", beginning: false).alternatives
/// // word "search" folded, part "search" part, form "search" form
/// ```
package struct SearchAnalyzer: Sendable {
    /// The revision of these rules: raise it whenever `document(_:)` gives other tokens for some text.
    static let fabricRevision = 1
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

    /// The index tokens of a message's text, in text order; positions never decrease.
    package func document(_ text: String) -> [IndexToken] {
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
            case .compound(let position, let range):
                let folded = cache.folded(text[range])
                emitter.emit(position, .word, folded)
                emitter.emit(position, .accented, cache.accented(text[range]), unless: folded)
            case .word(let position, let range, let inCompound):
                let word = text[range]
                let folded = cache.folded(word)
                emitter.emit(position, inCompound ? .part : .word, folded)
                emitter.emit(position, .accented, cache.accented(word), unless: folded)
                if let form = formsByRange[range] {
                    emitter.emit(position, .form, cache.folded(form[...]), unless: folded)
                }
                if let number = AnalysisFolding.groupedNumber(word) {
                    emitter.emit(position, .number, number)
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
        return emitter.tokens
    }

    /// What a typed term may match. `beginning` asks for words that begin with the term too, from its third letter
    /// (M15 for `term*`, M16 for the last term while typing); one or two letters never match a beginning (M17).
    package func term(_ typed: String, beginning: Bool) -> AnalyzedTerm {
        var work = AnalysisWork()
        let segments = TextSegments(typed, work: &work)
        let formsByRange = Self.formsByRange(forms.forms(in: typed))
        var elements: [[TermAlternative]] = []
        var compounds: [[TermAlternative]] = []
        var wordsOutsideCompounds = 0
        for unit in segments.units {
            switch unit {
            case .compound(_, let range):
                compounds.append(Self.wholeAlternatives(typed[range], form: nil))
            case .word(_, let range, let inCompound):
                elements.append(Self.wordAlternatives(typed[range], form: formsByRange[range], beginning: beginning))
                wordsOutsideCompounds += inCompound ? 0 : 1
            case .hanOrKana(_, let characters):
                elements.append(contentsOf: Self.hanOrKanaElements(characters))
                wordsOutsideCompounds += characters.count
            }
        }
        // A compound stands for the whole term only when it is the term: one compound and nothing beside it.
        let compound = compounds.count == 1 && wordsOutsideCompounds == 0 ? compounds[0] : []
        if elements.count == 1, compound.isEmpty {
            return AnalyzedTerm(alternatives: elements[0], parts: [])
        }
        if elements.count == 1 {
            return AnalyzedTerm(alternatives: Self.merged(compound + elements[0]), parts: [])
        }
        return AnalyzedTerm(alternatives: compound, parts: elements)
    }

    /// The alternatives of one typed word (M9, M11, M12, M3, M15 to M18): as written in a word, a part or a form; its
    /// accented spelling; its own form in a word or a form (the either-side rule); its digits as a number; and, when
    /// asked and the word has three letters or more, its beginning.
    private static func wordAlternatives(_ word: Substring, form: String?, beginning: Bool) -> [TermAlternative] {
        let folded = AnalysisFolding.folded(word)
        var alternatives = wholeAlternatives(word, form: form)
        alternatives.append(TermAlternative(token: folded, mark: .part, grade: .part))
        if let number = AnalysisFolding.groupedNumber(word) {
            alternatives.append(TermAlternative(token: number, mark: .number, grade: .folded))
            alternatives.append(TermAlternative(token: number, mark: .word, grade: .folded))
        } else if AnalysisFolding.isDigits(word) {
            alternatives.append(TermAlternative(token: folded, mark: .number, grade: .folded))
        }
        let letters = folded.unicodeScalars.filter { $0.properties.isAlphabetic }.count
        let isHangul = word.unicodeScalars.allSatisfy { AnalysisScript($0) == .hangul }
        if beginning, letters >= shortestBeginning, !isHangul {
            alternatives.append(TermAlternative(token: folded, mark: .word, grade: .beginning))
            alternatives.append(TermAlternative(token: folded, mark: .part, grade: .beginning))
        }
        return merged(alternatives)
    }

    /// The alternatives of a word or compound as a whole: as written, its accented spelling, and its form either side.
    private static func wholeAlternatives(_ word: Substring, form: String?) -> [TermAlternative] {
        let folded = AnalysisFolding.folded(word)
        guard !folded.isEmpty else {
            return []
        }
        var alternatives = [
            TermAlternative(token: folded, mark: .word, grade: .folded),
            TermAlternative(token: folded, mark: .form, grade: .form),
        ]
        let accented = AnalysisFolding.accented(word)
        if accented != folded {
            alternatives.insert(TermAlternative(token: accented, mark: .accented, grade: .accented), at: 0)
        }
        if let form {
            let foldedForm = AnalysisFolding.folded(form[...])
            if !foldedForm.isEmpty, foldedForm != folded {
                alternatives.append(TermAlternative(token: foldedForm, mark: .word, grade: .form))
                alternatives.append(TermAlternative(token: foldedForm, mark: .form, grade: .form))
            }
        }
        return alternatives
    }

    /// A run of Chinese or Japanese characters as phrase elements (M20): one character alone; otherwise each adjacent
    /// pair at its first character's position, and the last character at its own, so the elements stay consecutive.
    private static func hanOrKanaElements(_ characters: [String]) -> [[TermAlternative]] {
        characters.indices.map { index in
            if index + 1 < characters.count {
                return [TermAlternative(token: characters[index] + characters[index + 1], mark: .cjkPair, grade: .folded)]
            }
            return [TermAlternative(token: characters[index], mark: .cjkCharacter, grade: .folded)]
        }
    }

    /// The beginnings of a folded Korean word of three or more syllables, from two syllables to one short of the word,
    /// at most eight (M22: `학교` finds "학교에서").
    private static func hangulBeginnings(of word: String) -> [Substring] {
        guard let first = word.unicodeScalars.first, AnalysisScript(first) == .hangul, word.count >= 3, word.unicodeScalars.allSatisfy({ AnalysisScript($0) == .hangul }) else {
            return []
        }
        let longest = min(word.count - 1, longestHangulBeginning)
        return (2...longest).map { word.prefix($0) }
    }

    /// Alternatives with each (token, mark) once, keeping the best grade and the first place. A beginning asks for
    /// every token that begins with its text, not for that token whole, so it is kept apart from the whole token.
    private static func merged(_ alternatives: [TermAlternative]) -> [TermAlternative] {
        var best: [AlternativeKey: MatchGrade] = [:]
        var order: [AlternativeKey] = []
        for alternative in alternatives where !alternative.token.isEmpty {
            let key = AlternativeKey(token: alternative.token, mark: alternative.mark, beginning: alternative.grade == .beginning)
            if let grade = best[key] {
                best[key] = max(grade, alternative.grade)
            } else {
                best[key] = alternative.grade
                order.append(key)
            }
        }
        return order.compactMap { key in best[key].map { TermAlternative(token: key.token, mark: key.mark, grade: $0) } }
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
