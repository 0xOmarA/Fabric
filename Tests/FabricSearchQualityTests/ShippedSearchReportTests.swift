import FabricTestScratchTesting
import FabricTestSearchQuality
import Foundation
import Testing

/// Measures the shipped engine over the entire query book. The expected matches come from the corpus's labels.
@Suite(.scratchDirectory, .reportRun)
struct ShippedSearchReportTests {
    @Test func reportTheShippedReadersAnswers() async throws {
        // Arrange
        let corpus = try await SharedCorpus.corpus(.small)
        let engine = try await ShippedSearch.make(corpus)

        // Act
        let run: YardstickRun
        do {
            run = try await YardstickRun.measure(engine, on: corpus)
        } catch {
            await engine.close()
            throw error
        }
        await engine.close()
        let gaps = engine.gaps
        let results = corpus.queries.map {
            QueryResult(query: $0, run: run, gap: gaps[$0.text], firstTexts: engine.firstTexts(for: $0.text), searchedAs: engine.searchedAs(for: $0.text))
        }

        // Assert
        #expect(run.answers.count == corpus.queries.count)
        #expect(results.contains { result in result.firstPage.contains { result.best.contains($0.id) } })
        let report = SearchReport(graded: run.scores().questions, queries: results)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        if let destination = ProcessInfo.processInfo.environment["FABRIC_SHIPPED_SEARCH_REPORT"] {
            try data.write(to: URL(filePath: destination), options: .atomic)
        } else {
            print(String(decoding: data, as: UTF8.self))
        }
        let wrong = results.filter { $0.excludedBecause == nil && !$0.mistakes.isEmpty }
        print("SHIPPED SEARCH: \(wrong.count) wrong of \(results.count - results.filter { $0.excludedBecause != nil }.count) judged queries, \(report.graded) graded")
        if ProcessInfo.processInfo.environment["FABRIC_SHIPPED_SEARCH_STRICT"] == "1" {
            for result in wrong {
                Issue.record("Query \(result.id) \(result.text): \(result.mistakes.joined(separator: ", "))")
            }
        }
    }
}

private struct SearchReport: Encodable {
    let graded: Int
    let queries: [QueryResult]
}

private struct QueryResult: Encodable {
    let id: String
    let text: String
    let family: String
    let excludedBecause: String?
    let gap: String?
    /// The corrected spelling which supplied the first page when the query as typed found nothing.
    let searchedAs: String?
    let best: [String]
    let firstPage: [Answer]
    let returned: [String]
    let expectedFiltered: [String]?
    let mistakes: [String]
    let truncated: Bool

    init(query: GradedQuery, run: YardstickRun, gap: String?, firstTexts: [MessageID: String], searchedAs: String?) {
        let answers = run.answers(to: query)
        let returnedIDs = answers.relevant.map(\.message)
        let ids = Set(returnedIDs)
        let firstPageIDs = Set(answers.firstPage.map(\.message))
        let bestIDs = Set(query.grades.filter { $0.value == .answer }.keys)
        let missing = bestIDs.subtracting(firstPageIDs)
        let forbidden = query.forbidden.intersection(ids)
        id = query.id
        text = query.text
        family = query.queryClass.rawValue
        excludedBecause = Self.fixtureLimitation(for: query)
        self.gap = gap
        self.searchedAs = searchedAs
        best = bestIDs.sorted().map(\.raw)
        firstPage = answers.firstPage.map { Answer(id: $0.message.raw, text: firstTexts[$0.message] ?? "") }
        returned = returnedIDs.map(\.raw)
        expectedFiltered = query.queryClass.isFiltered ? query.relevant.sorted().map(\.raw) : nil
        truncated = answers.truncated

        var mistakes: [String] = []
        if !missing.isEmpty {
            mistakes.append("best labeled match off the first page: \(missing.sorted())")
        }
        if !forbidden.isEmpty {
            mistakes.append("forbidden labeled matches returned: \(forbidden.sorted())")
        }
        if query.queryClass.isFiltered, ids != query.relevant {
            mistakes.append("filtered set missing \(query.relevant.subtracting(ids).sorted()), unexpected \(ids.subtracting(query.relevant).sorted())")
        }
        for pair in query.orderedPairs {
            let first = returnedIDs.firstIndex(of: pair.first)
            let second = returnedIDs.firstIndex(of: pair.second)
            if let first, let second, first < second { continue }
            mistakes.append("\(pair.statement) requires \(pair.first) before \(pair.second)")
        }
        if !query.relevant.isEmpty && firstPageIDs.isEmpty {
            mistakes.append("empty first page for a query with a labeled answer")
        }
        self.mistakes = mistakes
    }

    /// These inputs need account facts the generated event fixture does not write.
    private static func fixtureLimitation(for query: GradedQuery) -> String? {
        if query.filter.with != nil || query.filter.isDirect || query.text.contains("in:@") {
            return "direct-room metadata and participation are not restored"
        }
        if query.filter.hasReaction || query.filter.hasPin || query.filter.isThread {
            return "reaction, pin or thread aggregate state is not restored"
        }
        if query.orderedPairs.contains(where: { ["R7", "R8", "R9", "R10.2", "R10.3", "R10.4"].contains($0.statement) }) {
            return "use, people and marked-message ranking facts are not restored in full"
        }
        if query.filter.mentionsMe {
            return "the corpus labels bare names and every room mention, while the shipped rule requires matching notification evidence"
        }
        return nil
    }
}

private struct Answer: Encodable {
    let id: String
    let text: String
}
