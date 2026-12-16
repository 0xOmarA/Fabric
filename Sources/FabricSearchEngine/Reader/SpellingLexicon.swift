package import FabricCore
package import FabricSearch

/// One term of the search file's word list with the number of messages that hold it (`fts5vocab` in `col` mode over
/// column `t` of `search_text`, SP2): the term as stored, mark prefix included.
package struct LexiconTerm: Sendable, Hashable {
    /// The term as the search file stores it: a written word bare, every other token behind its mark's prefix.
    package let stored: String
    /// How many messages hold the term.
    package let messages: Int

    /// A term and its message count.
    package init(stored: String, messages: Int) {
        self.stored = stored
        self.messages = messages
    }
}

/// The counted work of finding corrections for one query (SP10): words compared and distance cells filled. A query
/// that reaches `SpellingLexicon.comparisonCap` comparisons gets no suggestion, never a slow one.
package struct CorrectionWork: Sendable, Hashable {
    /// Lexicon words compared with a typed word.
    package var comparisons = 0
    /// Cells of the banded distance filled, over every comparison.
    package var cells = 0
    /// Whether the comparisons reached the cap, so the query gets no suggestion.
    package var reachedCap = false

    /// No work yet.
    package init() {}
}

/// The account's own written words with their message counts, held in memory for spelling help (SP1 to SP3, SP6,
/// SP7, SP10): only bare word tokens of 3 to 32 letters with no digit, at most `capacity` of them, the most frequent
/// kept; grouped by length so a typed word is compared only with words of a length within its allowed distance.
///
/// ```swift
/// let lexicon = SpellingLexicon(vocabulary)
/// var work = CorrectionWork()
/// let best = lexicon.corrections(of: UserText("seach"), work: &work).first  // search, in 41 messages, 1 edit
/// ```
package struct SpellingLexicon: Sendable {
    /// SP3: the most words kept, the most frequent first.
    package static let capacity = 300_000
    /// SP10: the most lexicon words compared for one query.
    package static let comparisonCap = 200_000
    /// SP1: the shortest candidate, in letters.
    package static let shortestCandidate = 3
    /// SP4, SP11: the longest typed word or candidate, in letters.
    package static let longestWord = SpellingHelp.longestTyped

    /// The kept words by their length in Unicode scalars, each length's words in code-point order.
    private let byLength: [Int: [LexiconEntry]]
    /// The kept words' message counts by word.
    private let counts: [String: Int]

    /// How many words the lexicon keeps.
    package var count: Int { counts.count }

    /// The lexicon of `terms` (SP1, SP3): marked tokens, terms holding a control character or a digit, terms
    /// shorter than three or longer than 32 letters and terms in no message are left out; of the rest, the
    /// `capacity` most frequent are kept, ties in code-point order.
    package init(_ terms: [LexiconTerm], capacity: Int = Self.capacity) {
        var best: [String: Int] = [:]
        for term in terms where term.messages > 0 && Self.isCandidate(term.stored) {
            best[term.stored] = max(best[term.stored] ?? 0, term.messages)
        }
        let kept = best.count <= capacity
            ? Array(best) : Array(best.sorted(by: Self.isMoreFrequent).prefix(max(0, capacity)))
        var byLength: [Int: [LexiconEntry]] = [:]
        for (word, messages) in kept {
            let scalars = Array(word.unicodeScalars)
            byLength[scalars.count, default: []].append(LexiconEntry(word: word, scalars: scalars, messages: messages))
        }
        self.byLength = byLength.mapValues { $0.sorted { Self.precedes($0.word, $1.word) } }
        counts = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }

    /// How many messages hold `word` as the lexicon keeps it; 0 when it keeps no such word.
    package func messages(holding word: String) -> Int {
        counts[word] ?? 0
    }

    /// Whether the vocabulary can correct `typed`, before opening the file's word list.
    package static func accepts(_ typed: UserText) -> Bool {
        SpellingHelp.isCorrectable(AnalysisFolding.folded(typed.searchCharacters[...]))
    }

    /// The corrections of `typed` best first (SP6, SP7, SP10): words within the allowed distance of the folded typed
    /// word, in more messages than the typed word itself, ordered by messages, then distance, then code point. Empty
    /// when the word is not one spelling help looks at (SP4), when the typed word is in at least as many messages as
    /// the best candidate, or when `work` reaches the comparison cap (then `work.reachedCap` is set).
    package func corrections(of typed: UserText, work: inout CorrectionWork) -> [SearchSuggestedWord] {
        let folded = AnalysisFolding.folded(typed.searchCharacters[...])
        guard SpellingHelp.isCorrectable(folded), !work.reachedCap else {
            return []
        }
        let scalars = Array(folded.unicodeScalars)
        let limit = SpellingDistance.limit(forLetters: scalars.count)
        let own = messages(holding: folded)
        var found: [SearchSuggestedWord] = []
        for length in (scalars.count - limit)...(scalars.count + limit) {
            for entry in byLength[length] ?? [] {
                guard work.comparisons < Self.comparisonCap else {
                    work.reachedCap = true
                    return []
                }
                work.comparisons += 1
                let distance = SpellingDistance.distance(scalars, entry.scalars, limit: limit, cells: &work.cells)
                guard let distance, distance > 0, entry.messages > own else {
                    continue
                }
                let word = UserText(entry.word)
                found.append(SearchSuggestedWord(word: word, messages: entry.messages, distance: distance))
            }
        }
        return found.sorted(by: Self.isBetter)
    }

    /// SP1: whether a stored term is a bare written word of 3 to 32 letters with no digit and no control character
    /// (every marked token starts with its mark's control prefix, U+0001 to U+0006).
    static func isCandidate(_ stored: String) -> Bool {
        var letters = 0
        for scalar in stored.unicodeScalars {
            if scalar.properties.generalCategory == .control || scalar.properties.numericType != nil {
                return false
            }
            letters += 1
            if letters > longestWord {
                return false
            }
        }
        return letters >= shortestCandidate
    }

    /// SP3's order: more messages first, then code-point order.
    private static func isMoreFrequent(_ left: (key: String, value: Int), _ right: (key: String, value: Int)) -> Bool {
        left.value != right.value ? left.value > right.value : precedes(left.key, right.key)
    }

    /// SP7's order: more messages first, then the smaller distance, then code-point order.
    private static func isBetter(_ left: SearchSuggestedWord, _ right: SearchSuggestedWord) -> Bool {
        if left.messages != right.messages {
            return left.messages > right.messages
        }
        if left.distance != right.distance {
            return left.distance < right.distance
        }
        return precedes(left.word.searchCharacters, right.word.searchCharacters)
    }

    /// Code-point order, the same on every machine and in every locale: Swift orders strings by the scalars of their
    /// canonical composition, and the index's words are already composed (`AnalysisFolding`).
    private static func precedes(_ left: String, _ right: String) -> Bool {
        left < right
    }
}

/// One word the lexicon keeps, with its scalars ready for the distance.
private struct LexiconEntry: Sendable {
    /// The word as the index holds it.
    let word: String
    /// The word's Unicode scalars.
    let scalars: [Unicode.Scalar]
    /// How many messages hold it.
    let messages: Int
}

/// The edit distance spelling help uses (SP6): optimal string alignment over Unicode scalars, where an insertion, a
/// deletion, a replacement or a swap of two neighbouring scalars is one edit each ("throguh" is one edit from
/// "through"), computed only in the band the limit allows and stopped as soon as it passes the limit (SP10).
enum SpellingDistance {
    /// SP6: the edits a typed word of `letters` letters may be corrected by: 1 up to eight letters, 2 from nine.
    static func limit(forLetters letters: Int) -> Int {
        letters >= 9 ? 2 : 1
    }

    /// The distance from `typed` to `word` when it is at most `limit`, nil otherwise; `cells` grows by the cells
    /// filled, at most (2 × limit + 1) × `typed.count`.
    static func distance(_ typed: [Unicode.Scalar], _ word: [Unicode.Scalar], limit: Int, cells: inout Int) -> Int? {
        let rows = typed.count
        let columns = word.count
        guard abs(rows - columns) <= limit else {
            return nil
        }
        guard rows > 0, columns > 0 else {
            return max(rows, columns)
        }
        let over = limit + 1
        var beforePrevious = [Int](repeating: over, count: columns + 1)
        var previous = (0...columns).map { $0 <= limit ? $0 : over }
        var current = [Int](repeating: over, count: columns + 1)
        for row in 1...rows {
            for column in 0...columns {
                current[column] = over
            }
            current[0] = row <= limit ? row : over
            var rowBest = current[0]
            let low = max(1, row - limit)
            let high = min(columns, row + limit)
            if low <= high {
                for column in low...high {
                    cells += 1
                    let same = typed[row - 1] == word[column - 1]
                    let replaced = previous[column - 1] + (same ? 0 : 1)
                    var value = min(previous[column] + 1, current[column - 1] + 1, replaced)
                    if row > 1, column > 1, typed[row - 1] == word[column - 2], typed[row - 2] == word[column - 1] {
                        value = min(value, beforePrevious[column - 2] + 1)
                    }
                    current[column] = min(value, over)
                    rowBest = min(rowBest, current[column])
                }
            }
            // A swap reaches two rows down only through a cell of this row no larger than itself, so a row
            // entirely over the limit ends the comparison.
            if rowBest > limit {
                return nil
            }
            (beforePrevious, previous, current) = (previous, current, beforePrevious)
        }
        return previous[columns] <= limit ? previous[columns] : nil
    }
}

/// The corrected query of a parsed query (search spec T1, T2, T8, design SP9), from the account's word list: the
/// engine's half of spelling help; what the page offers is `SpellingHelp.offer` in FabricSearch.
///
/// ```swift
/// var work = CorrectionWork()
/// let correction = SpellingCorrector.correct(parsed, with: lexicon, work: &work)
/// ```
package enum SpellingCorrector {
    /// T2, SP9: the query with each word spelling help looks at replaced by its best correction; nil when no word
    /// has one, or when the comparisons reach their cap (SP10: no suggestion, never a slow one).
    package static func correct(
        _ query: ParsedSearchQuery, with lexicon: SpellingLexicon, work: inout CorrectionWork
    ) -> QueryCorrection? {
        var replacements: [(span: QueryTextSpan, word: SearchSuggestedWord)] = []
        for (index, word) in SpellingHelp.correctableWords(in: query) {
            let corrections = lexicon.corrections(of: UserText(word), work: &work)
            if work.reachedCap {
                return nil
            }
            guard let best = corrections.first, let clause = query.clause(at: index) else {
                continue
            }
            replacements.append((span: clause.span, word: best))
        }
        guard !replacements.isEmpty else {
            return nil
        }
        var units = Array(query.text.utf16)
        for (span, word) in replacements.reversed() {
            units.replaceSubrange(span.start..<span.end, with: Array(word.word.searchCharacters.utf16))
        }
        return QueryCorrection(text: UserText(String(decoding: units, as: UTF16.self)), words: replacements.map(\.word.word))
    }
}
