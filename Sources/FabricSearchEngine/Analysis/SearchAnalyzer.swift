package import FabricCore
internal import Foundation

/// Turns a message's text into index tokens and a typed term into what may match it (search spec M1 to M14, O7;
/// search-engine-options 4.7, item 2), as the search file's contract (`IndexTokens.swift`, `SearchTextColumns`) wants
/// them. Pure functions over the system's word splitter and a `WordForms`: the same text gives the same tokens in the
/// same order on any thread.
///
/// A document's tokens: positions run 0, 1, 2… with no gap, each word of the system's splitter and each Chinese or
/// Japanese character taking one; at each position the written word comes first, then:
/// - where it has accents, the folded word, U+001E and its accented spelling (`.accented`, M18), so a term typed
///   without accents finds the accented spellings of exactly its word by the beginning "folded word, U+001E";
/// - its system word form where the data knows the word and the form differs (`.form`, M12);
/// - a number with group separators without them (`.number`, M3);
/// - for a word inside a compound joined by `_ - . / : @ # + '`, a part mark beside it (`.part`, M2, M11), so the
///   compound is the phrase of its words and each word alone grades as a part;
/// - the parts of a camelCase word as part marks (`.part`, M2, O7); letters and digits stay together;
/// - the beginnings of a Korean word of three or more syllables, from two syllables, as part marks (M22);
/// - for Chinese and Japanese, each character (`.cjkCharacter`) and the pair it starts (`.cjkPair`) (M20).
/// No token is empty or holds U+001D or U+001F; U+001E appears only as the accented token's separator (a message's
/// own control characters are removed before it is cut into words).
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
    static let fabricRevision: Int64 = 3
    /// Between the folded word and its accented spelling in an accented token (agreed with the search file's author
    /// 2026-11-17: the file refuses only U+001F and U+001D, and every query quotes the whole token).
    static let accentSeparator = "\u{1E}"
    /// The fewest letters a typed word's own base form needs to be searched, and a camelCase part to be indexed (M17,
    /// M24): a shorter base form would let a short name find a common short word (the system's base form of "Ana" is
    /// "an"), and a shorter part would let one or two letters match inside a longer word ("i" in "iPhone"). A message
    /// word keeps its base form whatever its length, so `go` still finds "went" (M17's own example).
    static let shortestForm = 3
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
        analyzedDocument(text).tokens
    }

    /// The index tokens of a message's effective text and where `AnalysisLimits` cut it, if anywhere: the writer keeps
    /// the cut with the record, so the search page can say that a message was searched only to a point.
    package func analyzedDocument(_ text: UserText) -> AnalyzedDocument {
        var work = AnalysisWork()
        return analyzed(text.searchCharacters, work: &work)
    }

    /// What a typed query term may match; `beginning` for `term*` and the suggestions' last term.
    package func term(_ typed: UserText, beginning: Bool) -> AnalyzedTerm {
        term(typed.searchCharacters, beginning: beginning)
    }

    /// The UTF-16 range in `text` of each position of `document(_:)`, element i for dense position i: the word, or the
    /// Chinese or Japanese character, the position's tokens were made from. Made in the same pass as the tokens, so the
    /// two agree position for position (the reader marks matches with it, S17).
    package func wordRanges(of text: UserText) -> [Range<Int>] {
        let characters = text.searchCharacters
        if let ranges = Self.asciiWordRanges(in: characters) { return ranges }
        return wordRangesByAnalysis(of: text)
    }

    /// The full analyser is needed when a position can disappear or token emission can stop before the last word.
    func wordRangesByAnalysis(of text: UserText) -> [Range<Int>] {
        var work = AnalysisWork()
        var ranges: [Int32: Range<String.Index>]? = [:]
        let characters = text.searchCharacters
        let document = analyzed(characters, work: &work, ranges: &ranges)
        return Self.utf16Ranges(document, ranges: ranges ?? [:], in: characters)
    }

    /// An ASCII word containing a letter or digit always emits a literal token. When even the upper bound on all
    /// its forms and marks fits, the splitter's positions are already the index's positions and need no lemmatizer.
    private static func asciiWordRanges(in whole: String) -> [Range<Int>]? {
        let text = AnalysisLimits.prefix(of: whole, utf8Bytes: AnalysisLimits.textBytes)
        guard text.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        var work = AnalysisWork()
        let segments = TextSegments(text, positionLimit: AnalysisLimits.positions, work: &work)
        var ranges: [Range<String.Index>?] = []
        ranges.reserveCapacity(Int(segments.positionCount))
        var maximumTokens = 0
        for unit in segments.units {
            switch unit {
            case .compound: continue
            case .hanOrKana: return nil
            case .word(_, let range, _):
                let bytes = text[range].utf8
                guard bytes.contains(where: { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else { return nil }
                let camelParts = bytes.contains(where: { (65...90).contains($0) }) ? AnalysisLimits.camelParts : 0
                maximumTokens += 5 + camelParts
                guard maximumTokens < AnalysisLimits.tokens else { return nil }
                ranges.append(range)
            }
        }
        return utf16Ranges(ranges, in: text)
    }

    /// The index tokens of `text`, in position order.
    func document(_ text: String) -> [IndexToken] {
        var work = AnalysisWork()
        return analyzed(text, work: &work).tokens
    }

    /// `document(_:)` with its cut, counting its steps in `work`. The text is cut to `AnalysisLimits.textBytes` before
    /// the system's splitter and tagger see it, positions stop at `positions`, tokens at `tokens`, and a token longer
    /// than `tokenBytes` keeps its beginning; so work and memory are linear in the text's length and bounded whatever
    /// the text holds.
    func analyzed(_ whole: String, work: inout AnalysisWork) -> AnalyzedDocument {
        var noRanges: [Int32: Range<String.Index>]?
        return analyzed(whole, work: &work, ranges: &noRanges)
    }

    /// The one pass behind `analyzed(_:work:)` and `wordRanges(of:)`: when `ranges` is given, it ends holding the range
    /// of `whole` each dense position was made from.
    private func analyzed(_ whole: String, work: inout AnalysisWork, ranges: inout [Int32: Range<String.Index>]?) -> AnalyzedDocument {
        var cut: Set<DocumentCut> = []
        let text = AnalysisLimits.prefix(of: whole, utf8Bytes: AnalysisLimits.textBytes)
        if text.utf8.count < whole.utf8.count {
            cut.insert(.textTooLong)
        }
        let segments = TextSegments(text, positionLimit: AnalysisLimits.positions, work: &work)
        if segments.stoppedAtPositionLimit {
            cut.insert(.tooManyWords)
        }
        let formsByRange = Self.formsByRange(forms.forms(in: text))
        var emitter = TokenEmitter(tokens: [])
        var cache = FoldCache()
        for unit in segments.units where !emitter.full {
            switch unit {
            case .compound:
                // A compound is the phrase of its words (each a word with a part mark beside it), not a token.
                continue
            case .word(let position, let range, let inCompound):
                ranges?[position] = range
                let word = text[range]
                let folded = cache.folded(word)
                emitter.emit(position, .word, folded)
                emitter.emitAccented(position, folded: folded, accented: cache.accented(word))
                if let form = formsByRange[range] {
                    emitter.emit(position, .form, cache.folded(form[...]), unless: folded)
                }
                if let number = AnalysisFolding.groupedNumber(word) {
                    emitter.emit(position, .number, number)
                }
                if inCompound {
                    emitter.emit(position, .part, folded)
                }
                for part in CamelCase.parts(of: word) where Self.isLongEnough(cache.folded(part)) {
                    emitter.emit(position, .part, cache.folded(part), unless: folded)
                }
                for beginning in Self.hangulBeginnings(of: folded) {
                    emitter.emit(position, .part, String(beginning))
                }
            case .hanOrKana(let position, let characters, let characterRanges):
                for (offset, character) in characters.enumerated() {
                    let at = position.addingReportingOverflow(Int32(clamping: offset))
                    let place = at.overflow ? Int32.max : at.partialValue
                    ranges?[place] = characterRanges[offset]
                    emitter.emit(place, .cjkCharacter, character)
                    if offset + 1 < characters.count {
                        emitter.emit(place, .cjkPair, character + characters[offset + 1])
                    }
                }
            }
        }
        work.count(emitter.tokens.count)
        if emitter.full {
            cut.insert(.tooManyTokens)
        }
        if emitter.shortened {
            cut.insert(.tokensShortened)
        }
        if let original = ranges {
            ranges = Self.densePositions(of: emitter.tokens, ranges: original)
        }
        return AnalyzedDocument(tokens: Self.dense(emitter.tokens), cut: cut)
    }

    /// `ranges`, keyed by the positions of `tokens` before renumbering, keyed instead by the dense positions
    /// `dense(_:)` gives them: a position that made no token is left out exactly as `dense(_:)` leaves it out.
    private static func densePositions(of tokens: [IndexToken], ranges: [Int32: Range<String.Index>]) -> [Int32: Range<String.Index>] {
        var byDense: [Int32: Range<String.Index>] = [:]
        var next: Int32 = 0
        var previous: Int32?
        for token in tokens where token.position != previous {
            previous = token.position
            byDense[next] = ranges[token.position]
            next += 1
        }
        return byDense
    }

    /// The UTF-16 ranges in `text` of `document`'s dense positions, from `ranges` keyed by dense position; a position
    /// with no range (none is expected) gets an empty range at the start, so element i stays position i.
    private static func utf16Ranges(
        _ document: AnalyzedDocument, ranges: [Int32: Range<String.Index>], in text: String
    ) -> [Range<Int>] {
        let count = Int(document.tokens.last.map { $0.position + 1 } ?? 0)
        return utf16Ranges((0..<count).map { ranges[Int32($0)] }, in: text)
    }

    private static func utf16Ranges(_ ranges: [Range<String.Index>?], in text: String) -> [Range<Int>] {
        let utf16 = text.utf16
        var index = utf16.startIndex
        var offset = 0
        return ranges.map { range in
            guard let range else { return 0..<0 }
            let start = offset + utf16.distance(from: index, to: range.lowerBound)
            offset = start + utf16.distance(from: range.lowerBound, to: range.upperBound)
            index = range.upperBound
            return start..<offset
        }
    }

    /// `tokens` with their positions renumbered 0, 1, 2… in order, so a position whose word folded to nothing (a lone
    /// combining mark) leaves no gap: the search file refuses one (`positionsNotDense`).
    static func dense(_ tokens: [IndexToken]) -> [IndexToken] {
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
    func term(_ wholeTyped: String, beginning: Bool) -> AnalyzedTerm {
        var work = AnalysisWork()
        let typed = AnalysisLimits.prefix(of: wholeTyped, utf8Bytes: AnalysisLimits.textBytes)
        let segments = TextSegments(typed, positionLimit: AnalysisLimits.positions, work: &work)
        let formsByRange = Dictionary(grouping: forms.queryForms(in: typed), by: \.0)
        var elements: [[TermAlternative]] = []
        for unit in segments.units {
            switch unit {
            case .compound:
                continue
            case .word(_, let range, _):
                elements.append(Self.wordAlternatives(typed[range], forms: (formsByRange[range] ?? []).map(\.1), beginning: beginning))
            case .hanOrKana(_, let characters, _):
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
        let wholeCompound = !beginning && segments.units.contains { unit in
            guard case .compound(_, let range) = unit else { return false }
            return range == typed.startIndex..<typed.endIndex
        }
        return AnalyzedTerm(alternatives: [], parts: elements, wholeCompound: wholeCompound)
    }

    /// One alternative: the token to look for, whether its beginning is enough, and the grade it earns.
    private static func alternative(_ text: String, _ mark: TokenMark, _ grade: MatchGrade, beginning: Bool = false) -> TermAlternative {
        let token = AnalysisLimits.prefix(of: text, utf8Bytes: AnalysisLimits.tokenBytes)
        return TermAlternative(token: IndexToken(position: 0, mark: mark, text: token), beginning: beginning, grade: grade)
    }

    /// The alternatives of one typed word (M3, M9, M11, M12, M15 to M18): as written; its accented spelling; its form
    /// either side (the term as written against a message word's form, the term's own form against a message word or
    /// form); the part mark, which grades a match inside a compound as a part; its digits as a number; and, when asked
    /// and the word has three letters or more, its beginning.
    private static func wordAlternatives(_ word: Substring, forms: [String], beginning: Bool) -> [TermAlternative] {
        let folded = AnalysisFolding.folded(word)
        guard !folded.isEmpty else {
            return []
        }
        var alternatives = [alternative(folded, .word, .folded), alternative(folded, .form, .form)]
        let accented = AnalysisFolding.accented(word)
        if accented != folded, !accented.isEmpty {
            if let token = accentedToken(folded: folded, accented: accented) {
                alternatives.insert(alternative(token, .accented, .accented), at: 0)
            }
        } else {
            // Typed without accents: a message word written the same way is the same word with the same accents
            // (R4, 10), and the probe finds an accented spelling of exactly this word at the word's position, which
            // caps it at 9 there, so "cafe" outranks "café" and "ecole" outranks "école" for what was typed.
            alternatives[0] = alternative(folded, .word, .accented)
            if folded.utf8.count < AnalysisLimits.tokenBytes {
                alternatives.append(alternative(folded + accentSeparator, .accented, .folded, beginning: true))
            }
        }
        for form in forms {
            let foldedForm = AnalysisFolding.folded(form[...])
            if isLongEnough(foldedForm), foldedForm != folded {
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

    /// Whether a typed word's base form or a camelCase part has `shortestForm` letters or more.
    private static func isLongEnough(_ folded: String) -> Bool {
        folded.count >= shortestForm
    }

    /// The accented token of a word (M18): the folded word, U+001E, then the accented spelling, cut so the whole
    /// stays within `AnalysisLimits.tokenBytes` by cutting the accented half only; nil when the folded word leaves no
    /// room for the separator.
    static func accentedToken(folded: String, accented: String) -> String? {
        let room = AnalysisLimits.tokenBytes - folded.utf8.count - accentSeparator.utf8.count
        guard room >= 0 else {
            return nil
        }
        return folded + accentSeparator + AnalysisLimits.prefix(of: accented, utf8Bytes: room)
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
    /// Whether a token was cut to `AnalysisLimits.tokenBytes`.
    private(set) var shortened = false

    /// Whether `AnalysisLimits.tokens` tokens are made; no more are added.
    var full: Bool { tokens.count >= AnalysisLimits.tokens }

    /// Adds a token unless its text is empty, equals `same`, or repeats the last token, or the limit is reached; a
    /// token longer than `AnalysisLimits.tokenBytes` keeps its beginning.
    mutating func emit(_ position: Int32, _ mark: TokenMark, _ whole: String, unless same: String? = nil) {
        guard !whole.isEmpty, whole != same, !full else {
            return
        }
        let text = AnalysisLimits.prefix(of: whole, utf8Bytes: AnalysisLimits.tokenBytes)
        if text.utf8.count < whole.utf8.count {
            shortened = true
        }
        if let last = tokens.last, last.position == position, last.mark == mark, last.text == text {
            return
        }
        tokens.append(IndexToken(position: position, mark: mark, text: text))
    }

    /// Adds the accented token of a word with accents (M18) unless its accented spelling is its folded one; marks the
    /// document shortened when the accented half was cut or the word has no room for one.
    mutating func emitAccented(_ position: Int32, folded: String, accented: String) {
        guard !accented.isEmpty, accented != folded, !full else {
            return
        }
        guard let token = SearchAnalyzer.accentedToken(folded: folded, accented: accented) else {
            shortened = true
            return
        }
        if token.utf8.count < folded.utf8.count + SearchAnalyzer.accentSeparator.utf8.count + accented.utf8.count {
            shortened = true
        }
        emit(position, .accented, token)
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
        let limit = AnalysisLimits.camelParts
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
            if breaks.count + 1 >= limit {
                break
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
