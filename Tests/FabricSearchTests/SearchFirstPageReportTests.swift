import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricSearch

/// DC 17's search first-page budget as a release-report figure (owner decision 18, docs/TESTING.md rule 4): the first
/// page of a common term, of two terms and of the common term in one quiet room, over 1,000,000 indexed documents,
/// on warm readers and on fresh reader connections. Each figure is written into the report against its 100 ms target
/// and never fails the run; what gates is the counted work (`FirstPageWorkTests`). The run still fails when a page is
/// not a full page of the newest matches. Only `scripts/test.sh report` runs it (`.reportRun`).
@Suite(.scratchDirectory, .serialized, .reportRun)
struct SearchFirstPageReportTests {
    /// Pages measured per query and per kind of reader.
    private static let samples = 20
    /// The BB 9.1 target (100 ms each), on the 95th percentile, in nanoseconds.
    private static let target = FigureTarget(.p95, limit: 100_000_000)

    /// Twenty warm and twenty cold first pages of each query over 1,000,000 documents, reported as `search.firstPage`,
    /// `search.firstPage.twoTerms` and `search.roomScopedCommonTerm`, each also with `.cold`.
    @Test func firstPageOverAMillionDocumentsReport() async throws {
        // Arrange
        var index = try await SeededIndex.make()
        try await index.grow(to: 1_000_000)
        var warm: [SeededQuery: [Duration]] = [:]
        var cold: [SeededQuery: [Duration]] = [:]
        var wrongPages: [String] = []

        // Act
        for query in SeededQuery.allCases {
            for _ in 0..<Self.samples {
                let warmPage = try await Self.timedFirstPage(query, on: index.store.readers)
                warm[query, default: []].append(warmPage.duration)
                let fresh = try ReaderPool(store: index.store.location, connections: ReaderCount(1), profile: .host, sealing: FixedKeys())
                let coldPage = try await Self.timedFirstPage(query, on: fresh)
                cold[query, default: []].append(coldPage.duration)
                if warmPage.events != query.newestMatches || coldPage.events != query.newestMatches {
                    wrongPages.append("\(query)")
                }
            }
        }

        // Assert
        #expect(wrongPages.isEmpty)
        for query in SeededQuery.allCases {
            try ReportRun.record(try ReportFigure(scenario: query.scenario, durations: warm[query] ?? [], target: Self.target))
            try ReportRun.record(try ReportFigure(scenario: query.scenario + ".cold", durations: cold[query] ?? [], target: Self.target))
        }
    }

    /// The first page of `query` on `readers` through a new session, and how long it took.
    private static func timedFirstPage(_ query: SeededQuery, on readers: ReaderPool) async throws -> TimedFirstPage {
        let session = SearchSession(readers: readers, damage: RecordingDamage())
        let start = ContinuousClock.now
        let outcome = try await session.firstPage(query.search)
        let duration = start.duration(to: ContinuousClock.now)
        guard case .page(let page) = outcome else {
            throw SearchStoreError.superseded
        }
        return TimedFirstPage(events: page.hits.map(\.event), duration: duration)
    }
}

/// One timed first page.
private struct TimedFirstPage: Sendable {
    /// The events of its hits, in order.
    let events: [EventId]
    /// How long it took.
    let duration: Duration
}

extension SeededQuery {
    /// The report scenario of the query (BB 9.1's search rows).
    fileprivate var scenario: String {
        switch self {
        case .commonTerm: "search.firstPage"
        case .twoTerms: "search.firstPage.twoTerms"
        case .quietRoom: "search.roomScopedCommonTerm"
        case .typedWord: "search.firstPage.typedWord"
        }
    }
}
