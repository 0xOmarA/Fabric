/// The rules no score can buy back: each fails outright on the first message that breaks it. Each names the spec
/// statements it checks (`docs/research/search-spec-proposal.md`).
package enum HardRule: String, Sendable, CaseIterable, CustomStringConvertible {
    /// M9, M12, M17, R3: every hit of a question with word boundaries holds every searched word as a whole word or
    /// another form of it (a word's beginning only when the query asks with `*`): never only inside a longer word,
    /// never only as the beginning of one, never without the word.
    case wholeWordsOnly
    /// The brief's rule: a whole-word match is never ranked below a match inside another word.
    case wholeWordAboveInsideWord
    /// M17, M24: one letter or digit finds only messages that hold it as a word.
    case singleLetterIsNotEverything
    /// Q3: a phrase question returns only messages holding the phrase, word for word, in order.
    case phraseOnlyPhrase
    /// Q2: an excluded word never appears in a hit.
    case excludedNeverAppears
    /// The modifiers of rule 2: no hit lies outside a filter.
    case filterNeverLeaks
    /// M9, M10, Q3, T3, P5: no message the truth forbids (inside a word, a different identifier, outside the query,
    /// deleted, edited away) is returned.
    case forbiddenNeverReturned
    /// P5: a deleted message, or words an edit removed, are never found.
    case removedNeverFound
    /// S17: every mark is a whole matched word (or run of matched words), and every matched word is marked.
    case marksAreWhatMatched
    /// Paging: every hit comes exactly once under each sort, pages joined in order.
    case pagingExactlyOnce
    /// R2: "Newest" and "Oldest" list exactly the messages "Most Relevant" lists.
    case sortsListTheSameMessages
    /// R2: "Newest" is newest first.
    case newestIsNewestFirst
    /// R2: "Oldest" is oldest first.
    case oldestIsOldestFirst
    /// T4: when the typed word is found nowhere and a correction within T1's bounds finds something, the corrected
    /// query's messages are listed.
    case correctsWhenNothingIsFound
    /// T3, T5: when the typed word finds messages, only messages holding it are listed; corrections are not mixed in.
    case typedFormIsNotMixedWithCorrections
    /// T1, T2: a term T1 never corrects (under five letters, too many edits, a number, a compound, a word with a digit,
    /// a phrase, an excluded term, a prefix, Chinese or Japanese, a modifier's value), or whose only correction is a
    /// word no indexed message holds, lists nothing that only a correction would find.
    case correctionsStayInBounds
    /// M5: a mention pill is found by its person's user ID and the ID's local part, and a pill of someone else with
    /// the same shown name is not.
    case mentionPillsMatchTheirPerson
    /// `mentions:`: every message the modifier admits is listed (a filter that lets nothing out but finds nothing is
    /// not a filter).
    case mentionsFindEveryMention
    /// Q1: a query with an uppercase `OR` lists exactly either side's messages (`OR` binding tighter than spaces), and
    /// a lowercase `or` is a word.
    case orListsEitherSide
    /// Q5: a repeated `from:` or `in:` lists either value's messages; a repeated `has:` both.
    case repeatedModifiersCombine
    /// Q8: a clause given twice counts once; the order of clauses does not matter.
    case repeatedClausesCountOnce
    /// Q12: a date modifier reads local days of the viewer's time zone: a question on a day summer time shortens or
    /// lengthens, or at local midnight, lists exactly its set.
    case datesAreReadInTheViewersTimeZone
    /// C1, C3: nothing this Mac does not hold readable is listed.
    case nothingUnheldIsListed
    /// C4, C5: the coverage note names every conversation of the scope this Mac does not hold whole, and no other.
    case coverageNamesEveryIncompleteConversation
    /// C4: the note's counts of messages waiting for keys and never readable are exact, conversation by conversation.
    case coverageCountsAreExact
    /// C6: where older history is not on this Mac, the note says how far back it searched: the day of the
    /// conversation's oldest held message.
    case coverageDateIsTheOldestHeld
    /// T1: such a term still matches as typed: every message that holds it as typed is listed (an excluded term that
    /// is not corrected excludes nothing).
    case termsBeyondBoundsMatchAsTyped
    /// R9: the same question twice gives the same first page, marks included.
    case sameQuerySameAnswer
    /// R11: the best match is on the first page even when hundreds of weaker matches are newer.
    case bestOfAllMatches

    /// Its name.
    package var description: String { rawValue }
}

/// One message that breaks a rule.
package struct Violation: Sendable, Hashable, CustomStringConvertible {
    /// The rule or statement.
    package let rule: String
    /// The question.
    package let query: String
    /// What happened.
    package let detail: String

    /// `rule q012 "text": detail`.
    package var description: String { "\(rule) \(query): \(detail)" }
}

extension YardstickRun {
    /// Every violation of `rule`.
    package func violations(of rule: HardRule) -> [Violation] {
        corpus.queries.flatMap { query in
            check(rule, query, answers(to: query)).map { Violation(rule: rule.rawValue, query: "\(query.id) \"\(query.text)\"", detail: $0) }
        }
    }

    /// The statements of order (R4 to R9, R10.1 to R10.4) the pair questions name.
    package var orderStatements: [String] {
        Array(Set(corpus.queries.flatMap(\.orderedPairs).map(\.statement))).sorted()
    }

    /// Every pair of `statement` the engine orders wrongly or leaves out.
    package func orderViolations(of statement: String) -> [Violation] {
        corpus.queries.flatMap { query in
            let order = answers(to: query).relevant.map(\.message)
            return query.orderedPairs.filter { $0.statement == statement }.compactMap { pair -> Violation? in
                guard let first = order.firstIndex(of: pair.first), let second = order.firstIndex(of: pair.second) else {
                    return Violation(rule: statement, query: "\(query.id) \"\(query.text)\"", detail: "\(pair.first) or \(pair.second) not listed")
                }
                return first < second
                    ? nil
                    : Violation(rule: statement, query: "\(query.id) \"\(query.text)\"", detail: "\(pair.second) at \(second + 1) before \(pair.first) at \(first + 1)")
            }
        }
    }

    /// The breaches of `rule` by the answers to `query`.
    private func check(_ rule: HardRule, _ query: GradedQuery, _ answers: QueryAnswers) -> [String] {
        let hits = answers.relevant
        switch rule {
        case .wholeWordsOnly:
            guard query.queryClass.hasWordBoundaries, query.queryClass != .singleLetter else { return [] }
            return hits.compactMap { hit in
                let match = worstMatch(query, hit.message)
                return match == .whole ? nil : "\(hit.message) holds a word only \(match.map { "\($0)" } ?? "not at all")"
            }
        case .singleLetterIsNotEverything:
            guard query.queryClass == .singleLetter else { return [] }
            return (answers.truncated ? ["more than \(YardstickRun.pageLimit) pages"] : [])
                + hits.compactMap { worstMatch(query, $0.message) == .whole ? nil : "\($0.message) holds \"\(query.text)\" only inside a word" }
        case .wholeWordAboveInsideWord:
            guard query.queryClass.hasWordBoundaries else { return [] }
            let kinds = hits.map { worstMatch(query, $0.message) }
            guard let firstInside = kinds.firstIndex(where: { $0 == .inside }),
                let lastWhole = kinds.lastIndex(where: { $0 == .whole }), firstInside < lastWhole
            else { return [] }
            return ["\(hits[firstInside].message) (inside a word) at \(firstInside + 1) above \(hits[lastWhole].message) (whole) at \(lastWhole + 1)"]
        case .phraseOnlyPhrase:
            guard !query.phrases.isEmpty else { return [] }
            return hits.compactMap { hit in
                let words = ReferenceText.words(of: text(hit.message))
                return query.phrases.allSatisfy { ReferenceText.holdsPhrase($0, in: words) } ? nil : "\(hit.message) lacks the phrase"
            }
        case .excludedNeverAppears:
            guard !query.excluded.isEmpty else { return [] }
            let excluded = Set(query.excluded.map(ReferenceText.fold))
            return hits.compactMap { hit in
                ReferenceText.foldedWords(of: text(hit.message)).contains(where: excluded.contains) ? "\(hit.message) holds an excluded word" : nil
            }
        case .filterNeverLeaks:
            guard !query.filter.isEmpty else { return [] }
            return hits.compactMap { hit in
                guard let message = corpus.message(hit.message) else { return "\(hit.message) is not in the corpus" }
                return query.filter.admits(message, in: corpus, threads: threads) ? nil : "\(hit.message) is outside the filter"
            }
        case .forbiddenNeverReturned:
            return hits.compactMap { hit in
                guard let grade = query.grades[hit.message], grade.isForbidden else { return nil }
                return "\(hit.message) (\(grade))"
            }
        case .removedNeverFound:
            return hits.compactMap { hit in
                guard let message = corpus.message(hit.message) else { return nil }
                if case .deleted = message.history { return "\(hit.message) is deleted" }
                return query.grades[hit.message] == .removed ? "\(hit.message) holds the words only before an edit" : nil
            }
        case .marksAreWhatMatched:
            guard query.queryClass.hasWordBoundaries || query.queryClass == .singleLetter else { return [] }
            return hits.compactMap { markFault(query, $0) }
        case .pagingExactlyOnce:
            let lists = [("Most Relevant", hits.map(\.message)), ("Newest", answers.newest), ("Oldest", answers.oldest)]
            return lists.filter { Set($0.1).count != $0.1.count }.map { "\($0.0) lists a message twice" }
        case .sortsListTheSameMessages:
            guard !answers.truncated else { return [] }
            let relevant = Set(hits.map(\.message))
            return (Set(answers.newest) == relevant ? [] : ["Newest lists \(answers.newest.count), Most Relevant \(relevant.count)"])
                + (Set(answers.oldest) == relevant ? [] : ["Oldest lists \(answers.oldest.count), Most Relevant \(relevant.count)"])
        case .newestIsNewestFirst:
            let times = answers.newest.map { corpus.message($0)?.time ?? 0 }
            return times == times.sorted(by: >) ? [] : ["Newest is not newest first"]
        case .oldestIsOldestFirst:
            let times = answers.oldest.map { corpus.message($0)?.time ?? 0 }
            return times == times.sorted() ? [] : ["Oldest is not oldest first"]
        case .correctsWhenNothingIsFound:
            guard isTypo(query), !typedFormIsFound(query) else { return [] }
            return hits.contains { query.relevant.contains($0.message) } ? [] : ["nothing the correction finds is listed (\(hits.count) hits)"]
        case .typedFormIsNotMixedWithCorrections:
            guard isTypo(query), typedFormIsFound(query) else { return [] }
            let typed = Set(terms(query))
            return hits.compactMap { hit in
                ReferenceText.foldedWords(of: text(hit.message)).contains(where: typed.contains) ? nil : "\(hit.message) lacks the typed word"
            }
        case .correctionsStayInBounds:
            guard query.queryClass == .typoBeyondBounds || query.queryClass == .typoInventedCorrection else { return [] }
            return Set(hits.map(\.message)).subtracting(query.relevant).sorted().map { "\($0) is listed but holds only a correction" }
        case .mentionPillsMatchTheirPerson:
            guard query.queryClass == .mentionByUserID else { return [] }
            let listed = Set(hits.map(\.message))
            return query.relevant.subtracting(listed).sorted().map { "\($0) pills the person and is not listed" }
                + listed.intersection(query.forbidden).sorted().map { "\($0) pills someone else with the same shown name" }
        case .mentionsFindEveryMention:
            guard query.queryClass == .mentionsFilter || query.queryClass == .mentionsMe else { return [] }
            return query.relevant.subtracting(hits.map(\.message)).sorted().map { "\($0) is a mention the modifier admits and is not listed" }
        case .orListsEitherSide, .repeatedModifiersCombine, .repeatedClausesCountOnce:
            guard query.queryClass == .orQuery, Self.booleanRule(of: query) == rule else { return [] }
            let listed = Set(hits.map(\.message))
            return query.relevant.subtracting(listed).sorted().map { "\($0) is in the set and is not listed" }
                + listed.subtracting(query.relevant).sorted().map { "\($0) is listed but outside the set" }
        case .datesAreReadInTheViewersTimeZone:
            guard query.queryClass == .timeZoneDates else { return [] }
            let listed = Set(hits.map(\.message))
            return query.relevant.subtracting(listed).sorted().map { "\($0) is on the local day and is not listed" }
                + listed.subtracting(query.relevant).sorted().map { "\($0) is listed but on another local day" }
        case .nothingUnheldIsListed:
            return hits.compactMap { hit in
                guard let message = corpus.message(hit.message), message.availability != .onThisMac else { return nil }
                return "\(hit.message) is not held by this Mac (\(message.availability)) and is listed"
            }
        case .coverageNamesEveryIncompleteConversation:
            guard query.queryClass == .coverage else { return [] }
            let truth = Set(corpus.coverage(in: query.filter.conversation).map(\.conversation))
            let said = Set(answers.firstPageCoverage.map(\.conversation))
            return truth.subtracting(said).sorted().map { "\(corpus.conversation($0).name) is incomplete and not named" }
                + said.subtracting(truth).sorted().map { "\(corpus.conversation($0).name) is named but complete or outside the scope" }
        case .coverageCountsAreExact:
            guard query.queryClass == .coverage else { return [] }
            let said = Dictionary(answers.firstPageCoverage.map { ($0.conversation, $0) }, uniquingKeysWith: { first, _ in first })
            return corpus.coverage(in: query.filter.conversation).compactMap { entry in
                guard let note = said[entry.conversation] else { return nil }
                return note.waitingForKeys == entry.waitingForKeys && note.neverReadable == entry.neverReadable
                    ? nil
                    : "\(corpus.conversation(entry.conversation).name): said \(note.waitingForKeys) waiting and \(note.neverReadable) never readable, is \(entry.waitingForKeys) and \(entry.neverReadable)"
            }
        case .coverageDateIsTheOldestHeld:
            guard query.queryClass == .coverage else { return [] }
            let said = Dictionary(answers.firstPageCoverage.map { ($0.conversation, $0) }, uniquingKeysWith: { first, _ in first })
            return corpus.coverage(in: query.filter.conversation).compactMap { entry in
                guard let back = entry.searchedBackTo, let note = said[entry.conversation] else { return nil }
                let saidDay = note.searchedBackTo.map { corpus.clock.day(containing: $0).description } ?? "no date"
                let day = corpus.clock.day(containing: back).description
                return saidDay == day ? nil : "\(corpus.conversation(entry.conversation).name): said \(saidDay), searched back to \(day)"
            }
        case .termsBeyondBoundsMatchAsTyped:
            guard query.queryClass == .typoBeyondBounds || query.queryClass == .typoInventedCorrection else { return [] }
            return query.relevant.subtracting(hits.map(\.message)).sorted().map { "\($0) holds the words as typed and is not listed" }
        case .sameQuerySameAnswer:
            return answers.firstPage == answers.firstPageAgain ? [] : ["the first page changed when asked again"]
        case .bestOfAllMatches:
            guard query.queryClass == .deepAnswer, let answer = query.grades.first(where: { $0.value == .answer })?.key else { return [] }
            return answers.firstPage.contains { $0.message == answer } ? [] : ["\(answer) is not on the first page"]
        }
    }

    /// The rule an `OR` question is judged by: a modifier in it is Q5's, an `OR` or `or` Q1's, a repeated clause Q8's.
    private static func booleanRule(of query: GradedQuery) -> HardRule {
        if query.text.contains(":") { return .repeatedModifiersCombine }
        if query.text.split(separator: " ").contains(where: { $0.lowercased() == "or" }) { return .orListsEitherSide }
        return .repeatedClausesCountOnce
    }

    /// Whether `query` is a typing-mistake question that a correction may answer (rule 8).
    private func isTypo(_ query: GradedQuery) -> Bool {
        [.misspelling, .typoWithinBounds, .typoFoundRarely].contains(query.queryClass)
    }

    /// Whether the word `query` types is found as typed: its answer holds it.
    private func typedFormIsFound(_ query: GradedQuery) -> Bool {
        guard let answer = query.grades.first(where: { $0.value == .answer })?.key else { return false }
        let typed = Set(terms(query))
        return ReferenceText.foldedWords(of: text(answer)).contains(where: typed.contains)
    }

    /// The text of `id`.
    private func text(_ id: MessageID) -> String {
        corpus.message(id)?.text ?? ""
    }

    /// The searched words of `query`, folded.
    private func terms(_ query: GradedQuery) -> [String] {
        query.words.flatMap(ReferenceText.foldedWords)
    }

    /// How the weakest searched word of `query` appears in `id`: whole (or a beginning, for a `*` query), beginning,
    /// inside, or nil when a word is missing.
    private func worstMatch(_ query: GradedQuery, _ id: MessageID) -> ReferenceText.WordMatch? {
        let words = ReferenceText.words(of: text(id))
        let prefix = query.text.contains("*")
        var worst = ReferenceText.WordMatch.whole
        for term in terms(query) {
            guard var match = ReferenceText.bestMatch(of: term, in: words) else { return nil }
            if prefix, match == .beginning { match = .whole }
            worst = max(worst, match)
        }
        return worst
    }

    /// Why the marks of `hit` are wrong, or nil: a mark outside the text, overlapping another, not starting and ending
    /// at word boundaries, covering a word that did not match; or a matched word left unmarked.
    private func markFault(_ query: GradedQuery, _ hit: YardstickHit) -> String? {
        let text = text(hit.message)
        let words = ReferenceText.words(of: text)
        let prefix = query.text.contains("*")
        let terms = terms(query)
        func matched(_ word: ReferenceText.Word) -> Bool {
            terms.contains { term in
                let match = ReferenceText.match(word.folded, term: term)
                return match == .whole || (prefix && match == .beginning)
            }
        }
        let marks = hit.marks.sorted()
        for (index, mark) in marks.enumerated() {
            if index > 0, marks[index - 1].end > mark.start { return "marks overlap in \(hit.message)" }
            guard let first = words.firstIndex(where: { $0.range.start == mark.start }),
                let last = words.firstIndex(where: { $0.range.end == mark.end }), first <= last
            else {
                return "a mark of \(hit.message) at \(mark.start)+\(mark.length) does not cover whole words: \"\(ReferenceText.substring(text, mark) ?? "")\""
            }
            if !words[first...last].allSatisfy(matched) {
                return "a mark of \(hit.message) covers a word that did not match: \"\(ReferenceText.substring(text, mark) ?? "")\""
            }
        }
        if query.phrases.isEmpty {
            for word in words where matched(word) && !marks.contains(where: { $0.start <= word.range.start && word.range.end <= $0.end }) {
                return "\(hit.message) leaves \"\(word.folded)\" unmarked"
            }
        } else if marks.isEmpty {
            return "\(hit.message) has no mark"
        }
        return nil
    }
}
