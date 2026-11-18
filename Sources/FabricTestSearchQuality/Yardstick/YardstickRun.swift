/// One engine's answers to every question of a corpus: every page under each sort, the first page asked twice, and the
/// first page's counted work. Everything the measures and the hard rules judge comes from here, so an engine is asked
/// each thing once.
///
/// ```swift
/// let run = try await YardstickRun.measure(engine, on: corpus)
/// let scores = run.scores()
/// let violations = run.violations(of: .wholeWordsOnly)
/// ```
package struct YardstickRun: Sendable {
    /// The corpus asked.
    package let corpus: Corpus
    /// The answers, by question id.
    package let answers: [String: QueryAnswers]
    /// Who wrote in each thread.
    package let threads: ThreadIndex

    /// The most pages read for one sort of one question: past it the list is taken as unbounded (a one-letter
    /// question that returns everything, or a cursor that never ends).
    package static let pageLimit = 40

    /// Asks `engine` every question of `corpus`.
    @concurrent
    package static func measure(_ engine: some SearchEngineUnderTest, on corpus: Corpus) async throws -> YardstickRun {
        var answers: [String: QueryAnswers] = [:]
        for query in corpus.queries {
            answers[query.id] = try await QueryAnswers.ask(engine, query.text)
        }
        return YardstickRun(corpus: corpus, answers: answers, threads: ThreadIndex(corpus))
    }

    /// The answers to `query`.
    package func answers(to query: GradedQuery) -> QueryAnswers {
        answers[query.id] ?? QueryAnswers.empty
    }
}

/// What an engine answered to one question.
package struct QueryAnswers: Sendable {
    /// Every hit under "Most Relevant", page after page.
    package let relevant: [YardstickHit]
    /// The hits of the first page alone.
    package let firstPage: [YardstickHit]
    /// The first page asked a second time.
    package let firstPageAgain: [YardstickHit]
    /// Every hit under "Newest".
    package let newest: [MessageID]
    /// Every hit under "Oldest".
    package let oldest: [MessageID]
    /// The first page's counted work under "Most Relevant".
    package let firstPageWork: CountedWork
    /// Whether some sort reached `YardstickRun.pageLimit` pages with more to come.
    package let truncated: Bool
    /// The coverage note of the first page under "Most Relevant".
    package let firstPageCoverage: [YardstickCoverage]

    /// No answers.
    static let empty = QueryAnswers(
        relevant: [], firstPage: [], firstPageAgain: [], newest: [], oldest: [], firstPageWork: .none, truncated: false, firstPageCoverage: [])

    /// Asks `engine` for `text` under every sort.
    static func ask(_ engine: some SearchEngineUnderTest, _ text: String) async throws -> QueryAnswers {
        let relevant = try await pages(engine, text, .relevant)
        let again = try await engine.page(YardstickRequest(query: text, order: .relevant))
        let newest = try await pages(engine, text, .newest)
        let oldest = try await pages(engine, text, .oldest)
        return QueryAnswers(
            relevant: relevant.hits, firstPage: relevant.first.hits, firstPageAgain: again.hits, newest: newest.hits.map(\.message),
            oldest: oldest.hits.map(\.message), firstPageWork: relevant.first.work,
            truncated: relevant.truncated || newest.truncated || oldest.truncated, firstPageCoverage: relevant.first.coverage)
    }

    /// Every page of `text` under `order`, up to the page limit.
    private static func pages(_ engine: some SearchEngineUnderTest, _ text: String, _ order: YardstickOrder) async throws
        -> (hits: [YardstickHit], first: YardstickPage, truncated: Bool)
    {
        let first = try await engine.page(YardstickRequest(query: text, order: order))
        var hits = first.hits
        var next = first.next
        var count = 1
        while let cursor = next, count < YardstickRun.pageLimit {
            let page = try await engine.page(YardstickRequest(query: text, order: order, after: cursor))
            hits += page.hits
            next = page.next
            count += 1
        }
        return (hits, first, next != nil)
    }
}
