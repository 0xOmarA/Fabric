package import FabricCore

/// The corrected query of a query (SP9): its text with every corrected word replaced, and each word's correction.
package struct QueryCorrection: Sendable, Hashable {
    /// The query's text with each corrected word replaced by its correction, every other character as typed.
    package let text: UserText
    /// The best correction of each corrected word, in the order typed (SP7).
    package let words: [SpellingCorrection]

    /// A corrected query.
    package init(text: UserText, words: [SpellingCorrection]) {
        self.text = text
        self.words = words
    }
}

/// What the results page offers for a query its spelling help corrected (T4, T5, T9, SP8).
package enum SpellingOffer: Sendable, Hashable {
    /// T4: the query as typed found nothing; the corrected query's results are shown under "Showing results for …",
    /// with the link "Search for “…” instead" that runs the query as typed (T9).
    case showingResultsFor(UserText)
    /// T5: the query as typed found one or two messages, shown as typed; "Did you mean …?" runs the corrected query.
    case didYouMean(UserText)
}

/// Spelling help over a parsed query (search spec T1 to T9, design SP4, SP5, SP8, SP9): which words it looks at, the
/// corrected query, and what the page offers.
///
/// ```swift
/// var work = CorrectionWork()
/// let correction = SpellingHelp.correct(parsed, with: lexicon, work: &work)
/// let found = correction.map { count($0.text) } ?? 0
/// let offer = SpellingHelp.offer(typedFinds: typedFinds, correctedFinds: found, correction: correction)
/// ```
package enum SpellingHelp {
    /// T1, SP4: the shortest typed word spelling help looks at, in letters.
    package static let shortestTyped = 5
    /// T3, T5, SP5: a query that finds this many messages as typed is never corrected.
    package static let enoughFound = 3
    /// T5, SP8: how many times the messages of the query as typed the corrected query must find for "Did you mean".
    package static let didYouMeanFactor = 3

    /// T1, SP4: whether a folded typed word is one spelling help looks at: 5 to 32 letters, every one a letter outside
    /// Chinese, Japanese and Korean (so no digit, no compound joiner, no punctuation).
    package static func isCorrectable(_ folded: String) -> Bool {
        var letters = 0
        for scalar in folded.unicodeScalars {
            guard scalar.properties.isAlphabetic, ScalarClass(scalar) != .cjk else {
                return false
            }
            letters += 1
        }
        return (shortestTyped...SpellingLexicon.longestWord).contains(letters)
    }

    /// T1, T8, SP4: the words of `query` spelling help looks at, in the order typed. None when the query holds a
    /// quoted phrase or a filter anywhere, so a careful query is never rewritten under the person; excluded words
    /// (`-x`) and beginnings (`x*`) are never looked at.
    package static func correctableWords(in query: ParsedSearchQuery) -> [(index: SearchClauseIndex, word: String)] {
        var words: [(index: SearchClauseIndex, word: String)] = []
        for (index, clause) in query.indexedClauses {
            switch clause.body {
            case .phrase, .filter:
                return []
            case .word(let word):
                if !clause.excluded, isCorrectable(SearchNormalizer.normalize(word)) {
                    words.append((index: index, word: word))
                }
            case .prefix:
                continue
            }
        }
        return words
    }

    /// T2, SP9: the query with each word spelling help looks at replaced by its best correction; nil when no word
    /// has one, or when the comparisons reach their cap (SP10: no suggestion, never a slow one).
    package static func correct(
        _ query: ParsedSearchQuery, with lexicon: SpellingLexicon, work: inout CorrectionWork
    ) -> QueryCorrection? {
        var replacements: [(span: QueryTextSpan, word: SpellingCorrection)] = []
        for (index, word) in correctableWords(in: query) {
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
            units.replaceSubrange(span.start..<span.end, with: Array(SearchTextAccess.characters(of: word.word).utf16))
        }
        return QueryCorrection(text: UserText(String(decoding: units, as: UTF16.self)), words: replacements.map(\.word))
    }

    /// T3 to T5, T9, SP5, SP8: what the page offers when the query as typed found `typedFinds` messages and the
    /// corrected query finds `correctedFinds`. Nothing from three messages on, and nothing for a query the person
    /// chose to search as typed (`asTypedByChoice`, T9's link); "Showing results for" when the query as typed found
    /// none and the corrected query finds at least one; "Did you mean" when it found one or two and the corrected
    /// query finds at least three times as many.
    package static func offer(
        typedFinds: Int, correctedFinds: Int, correction: QueryCorrection?, asTypedByChoice: Bool = false
    ) -> SpellingOffer? {
        guard let correction, typedFinds < enoughFound, !asTypedByChoice else {
            return nil
        }
        if typedFinds == 0 {
            return correctedFinds >= 1 ? .showingResultsFor(correction.text) : nil
        }
        return correctedFinds >= didYouMeanFactor * typedFinds ? .didYouMean(correction.text) : nil
    }
}
