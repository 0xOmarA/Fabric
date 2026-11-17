package import FabricCore

/// The corrected query of a query (SP9): its text with every corrected word replaced, and each replacement with the
/// message counts SP8 weighs.
package struct QueryCorrection: Sendable, Hashable {
    /// The query's text with each corrected word replaced by its correction.
    package let text: UserText
    /// Each corrected word: the correction and how many messages hold the word as typed (folded).
    package let words: [CorrectedWord]

    /// A corrected query.
    package init(text: UserText, words: [CorrectedWord]) {
        self.text = text
        self.words = words
    }
}

/// One word of a corrected query (SP9).
package struct CorrectedWord: Sendable, Hashable {
    /// The best correction of the word (SP7).
    package let correction: SpellingCorrection
    /// How many messages hold the word as typed, folded; 0 when the lexicon keeps no such word.
    package let typedMessages: Int

    /// A corrected word.
    package init(correction: SpellingCorrection, typedMessages: Int) {
        self.correction = correction
        self.typedMessages = typedMessages
    }
}

/// What the results page offers for a query its spelling help corrected (T4, T5, SP8).
package enum SpellingOffer: Sendable, Hashable {
    /// T4: the query as typed found nothing; the corrected query's results are shown under "Showing results for …",
    /// with "Search instead for …" the query as typed.
    case showingResultsFor(UserText)
    /// T5: the query as typed found one or two messages; "Did you mean …?" offers the corrected query.
    case didYouMean(UserText)
}

/// Spelling help over a parsed query (search spec T1 to T7, SP4, SP5, SP8, SP9): which words it looks at, the
/// corrected query, and what the page offers.
///
/// ```swift
/// var work = CorrectionWork()
/// let correction = SpellingHelp.correct(parsed, with: lexicon, work: &work)
/// let offer = SpellingHelp.offer(typedFinds: firstPage.count, correction: correction)
/// ```
package enum SpellingHelp {
    /// SP4: the shortest typed word spelling help looks at, in letters.
    package static let shortestTyped = 5
    /// SP5: a query that finds this many messages as typed is never corrected.
    package static let enoughFound = 3
    /// SP8: how many times the messages of the word as typed a correction must be in for "Did you mean".
    package static let didYouMeanFactor = 3

    /// SP4: whether a folded typed word is one spelling help looks at: 5 to 32 letters, every one a letter outside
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

    /// SP4: the words of `query` spelling help looks at, in the order typed. None when the query holds a quoted
    /// phrase or a filter anywhere, so a careful query is never rewritten; excluded words (`-x`) and beginnings
    /// (`x*`) are never looked at.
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

    /// SP9: the query with each word spelling help looks at replaced by its best correction; nil when no word has
    /// one, or when the comparisons reach their cap (SP10: no suggestion, never a slow one).
    package static func correct(
        _ query: ParsedSearchQuery, with lexicon: SpellingLexicon, work: inout CorrectionWork
    ) -> QueryCorrection? {
        var replacements: [(span: QueryTextSpan, word: CorrectedWord)] = []
        for (index, word) in correctableWords(in: query) {
            let corrections = lexicon.corrections(of: UserText(word), work: &work)
            if work.reachedCap {
                return nil
            }
            guard let best = corrections.first, let clause = query.clause(at: index) else {
                continue
            }
            let typedMessages = lexicon.messages(holding: SearchNormalizer.normalize(word))
            let corrected = CorrectedWord(correction: best, typedMessages: typedMessages)
            replacements.append((span: clause.span, word: corrected))
        }
        guard !replacements.isEmpty else {
            return nil
        }
        var units = Array(query.text.utf16)
        for (span, word) in replacements.reversed() {
            let written = Array(SearchTextAccess.characters(of: word.correction.word).utf16)
            units.replaceSubrange(span.start..<span.end, with: written)
        }
        return QueryCorrection(text: UserText(String(decoding: units, as: UTF16.self)), words: replacements.map(\.word))
    }

    /// SP5, SP8, SP9: what the page offers when the query as typed found `typedFinds` messages. Nothing from three
    /// messages on; "Showing results for" when it found none and every corrected word is in at least one message;
    /// "Did you mean" when it found one or two and every corrected word is in at least three times as many messages
    /// as the word as typed.
    package static func offer(typedFinds: Int, correction: QueryCorrection?) -> SpellingOffer? {
        guard let correction, typedFinds < enoughFound else {
            return nil
        }
        if typedFinds == 0 {
            let found = correction.words.allSatisfy { $0.correction.messages >= 1 }
            return found ? .showingResultsFor(correction.text) : nil
        }
        let strong = correction.words.allSatisfy { $0.correction.messages >= didYouMeanFactor * $0.typedMessages }
        return strong ? .didYouMean(correction.text) : nil
    }
}
