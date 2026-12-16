import FabricSearch
import FabricTestScratchTesting
import FabricTestSearchQuality
import Foundation
import Testing

@Suite(.scratchDirectory)
struct ReaderCorpusTests {
    @Test func theShippedReaderAnswersTheQueryBook() async throws {
        let report = try await SearchReport.measure()
        for result in report.queries where result.excludedBecause == nil {
            for mistake in result.mistakes {
                Issue.record("Query \(result.id) \(result.text) — \(mistake)")
            }
        }
    }
}

@Suite(.scratchDirectory, .reportRun)
struct ShippedSearchReportTests {
    @Test func reportTheShippedReadersAnswers() async throws {
        let report = try await SearchReport.measure()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        if let destination = ProcessInfo.processInfo.environment["FABRIC_SHIPPED_SEARCH_REPORT"] {
            try data.write(to: URL(filePath: destination), options: .atomic)
        } else {
            print(String(decoding: data, as: UTF8.self))
        }
    }
}

private struct SearchReport: Encodable {
    let graded: Int
    let queries: [QueryResult]

    static func measure() async throws -> SearchReport {
        let corpus = try CorpusGenerator.make(size: .small)
        return try await ShippedSearch.withReader(corpus) { reader in
            var results: [QueryResult] = []
            for query in corpus.queries {
                results.append(try await QueryResult(query, reader: reader))
            }
            return SearchReport(graded: corpus.queries.count(where: { $0.queryClass.isGraded }), queries: results)
        }
    }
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

    init(_ query: GradedQuery, reader: ShippedSearch) async throws {
        let first = try await reader.page(query.text)
        var returnedIDs = first.hits.map(\.message)
        var next = first.next
        // Continue with the corrected query if one supplied the first page. Bound very common terms to 40 pages.
        for _ in 1..<40 {
            guard let cursor = next else { break }
            let page = try await reader.page(first.searched, after: cursor)
            #expect(page.gap == nil)
            returnedIDs.append(contentsOf: page.hits.map(\.message))
            next = page.next
        }
        let ids = Set(returnedIDs)
        let firstPageIDs = Set(first.hits.map(\.message))
        let bestIDs = Set(query.grades.filter { $0.value == .answer }.keys)
        let missing = bestIDs.subtracting(firstPageIDs)
        let forbidden = query.forbidden.intersection(ids)
        id = query.id
        text = query.text
        family = query.queryClass.rawValue
        excludedBecause = Self.fixtureLimitation(for: query)
        gap = first.gap
        searchedAs = first.searched == query.text ? nil : first.searched
        best = bestIDs.sorted().map(\.raw)
        firstPage = first.hits.map { Answer(id: $0.message.raw, text: $0.text) }
        returned = returnedIDs.map(\.raw)
        expectedFiltered = query.queryClass.isFiltered ? query.relevant.sorted().map(\.raw) : nil
        truncated = next != nil

        var mistakes: [String] = []
        if ids.count != returnedIDs.count { mistakes.append("duplicate message across pages") }
        // The misspelled user modifier intentionally resolves to nobody.
        if let gap, query.text != "ptarmigan from:@prman" { mistakes.append(gap) }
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
