import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricSearch

/// The first-page budget of search (DC 17, BB 9.1 `search.firstPage` and `search.roomScopedCommonTerm`, SEARCH-07) as
/// counted work: a first page reads the same candidates and runs the same statement steps over 10,000 and 100,000
/// indexed documents, account-wide and scoped to one quiet room for a term in 60% of the account's messages, on warm
/// readers and on fresh ones. The wall-clock first page over 1,000,000 documents is a report
/// (`SearchFirstPageReportTests`), never a gate.
@Suite(.scratchDirectory)
struct FirstPageWorkTests {
    /// The candidate statement streams FTS5's rowid order and stops at its `LIMIT` (no temporary B-tree sorts the
    /// matches), and every first page, of a common term, of two terms and of the common term in the quiet room, runs
    /// one candidate batch (the whole-word group fills it), a word still being typed two (the whole-word group's empty
    /// one, then the word-beginning group's), examines exactly its 30 hits, finds the newest 30 matches, and runs as many statement
    /// steps over 100,000 documents as over 10,000, and on fresh readers as on warm ones. The quiet room's page holds
    /// only its own messages, which the room token inside the MATCH guarantees.
    @Test func firstPageStepsAreEqualAtTenAndHundredThousandDocuments() async throws {
        // Arrange
        var index = try await SeededIndex.make()
        let plan = try Self.candidatePlan(of: index.store)
        let atTenThousand = try await Self.firstPages(on: index.store.readers)
        let rowsAtTenThousand = try await Self.indexRows(of: index.store)
        try await index.grow(to: 100_000)

        // Act
        let atHundredThousand = try await Self.firstPages(on: index.store.readers)
        let rowsAtHundredThousand = try await Self.indexRows(of: index.store)
        let fresh = try ReaderPool(store: index.store.location, connections: ReaderCount(1), profile: .host, sealing: FixedKeys())
        let onFreshReaders = try await Self.firstPages(on: fresh)

        // Assert
        #expect(plan.contains { $0.hasPrefix("SCAN search_fts VIRTUAL TABLE") })
        #expect(!plan.contains { $0.contains("TEMP B-TREE") })
        #expect(rowsAtTenThousand == 10_000)
        #expect(rowsAtHundredThousand == 100_000)
        for query in SeededQuery.allCases {
            let ten = try #require(atTenThousand[query])
            let hundred = try #require(atHundredThousand[query])
            let cold = try #require(onFreshReaders[query])
            #expect(ten.hits.map(\.event) == query.newestMatches, "\(query)")
            #expect(hundred.hits.map(\.event) == query.newestMatches, "\(query)")
            #expect(cold.hits.map(\.event) == query.newestMatches, "\(query)")
            #expect(ten.work.candidateBatches == query.candidateBatches, "\(query)")
            #expect(ten.work.candidatesExamined == SearchSession.pageSize, "\(query)")
            #expect(hundred.work == ten.work, "\(query)")
            #expect(cold.work == ten.work, "\(query)")
        }
        #expect(atTenThousand[.quietRoom]?.hits.allSatisfy { $0.room == SeededIndex.quietRoom } == true)
    }

    /// The `EXPLAIN QUERY PLAN` lines of the candidate statement on the store.
    private static func candidatePlan(of store: SearchStore) throws -> [String] {
        let connection = try SQLiteConnection(path: store.location.paths.store.path(percentEncoded: false), mode: .readOnly)
        defer { connection.close() }
        let statement = try connection.prepareUncached("EXPLAIN QUERY PLAN \(CandidateQuery.below.sql)")
        var details: [String] = []
        while try statement.step() == .row {
            if case .text(let detail) = statement.column(at: 3) {
                details.append(detail)
            }
        }
        return details
    }

    /// The documents of `search_fts`, counted in its `_docsize` shadow table (one row per document), which a count
    /// over the B-tree answers without scanning the index.
    private static func indexRows(of store: SearchStore) async throws -> Int64 {
        try await store.read { snapshot throws(StoreFailure) in try snapshot.query(IndexRowCount.all, NoBindings()).first ?? 0 }
    }

    /// The first page of every query, each through its own `SearchSession` on `readers`.
    private static func firstPages(on readers: ReaderPool) async throws -> [SeededQuery: SearchPage] {
        var pages: [SeededQuery: SearchPage] = [:]
        for query in SeededQuery.allCases {
            let session = SearchSession(readers: readers, damage: RecordingDamage())
            guard case .page(let page) = try await session.firstPage(query.search) else {
                throw SearchStoreError.superseded
            }
            pages[query] = page
        }
        return pages
    }
}

/// Counts the index's documents.
private enum IndexRowCount: StoreQuery {
    /// Every row.
    case all
    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64
    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM search_fts_docsize" }
    /// `search`.
    var module: SchemaModuleID { .search }
}
