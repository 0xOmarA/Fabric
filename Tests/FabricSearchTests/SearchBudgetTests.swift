import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricSearch

/// The wall-clock budgets of search (DC 17, BB 9.1 `search.firstPage`, `search.roomScopedCommonTerm`, SEARCH-07):
/// the first page of a query over 1,000,000 indexed events within 100 ms, account-wide and scoped to one quiet
/// room for a term in 60% of the account's messages, warm and after a cold launch. Measured, not counted, so the
/// suite runs with `scripts/test.sh bench`, alone, from a release build.
///
/// The index is seeded through FabricSearch's own tokenizer, blind hashing and document statements (the rows the
/// projection writes), with hashes memoised per distinct token so seeding a million documents takes a minute
/// instead of an hour; the queries then run through `SearchSession` exactly as in the app.
@Suite(.serialized, .scratchDirectory)
struct SearchBudgetTests {
    /// Documents in the index.
    static let documentCount = 1_000_000
    /// Messages of the quiet room.
    static let quietCount = 300
    /// The first-page budget.
    static let budget = Duration.milliseconds(100)

    /// 100 ms first page on 1,000,000 events, account-wide, for a common term and for a two-term query.
    @Test func accountWideFirstPageOnAMillionEventsWithin100ms() async throws {
        // Arrange
        let seeded = try await MillionEventIndex.seed()
        let session = SearchSession(readers: seeded.store.readers, damage: RecordingDamage())
        _ = try await session.firstPage(SearchQuery(text: UserText("update"), scope: .account, sequence: 1))

        // Act
        let common = try await Self.timed { try await session.firstPage(SearchQuery(text: UserText("update"), scope: .account, sequence: 2)) }
        let pair = try await Self.timed { try await session.firstPage(SearchQuery(text: UserText("deploy rollback"), scope: .account, sequence: 3)) }

        // Assert
        #expect(common.duration < Self.budget, "common term took \(common.duration)")
        #expect(pair.duration < Self.budget, "two terms took \(pair.duration)")
        #expect(common.hits == SearchSession.pageSize)
        #expect(pair.hits == SearchSession.pageSize)
        await seeded.store.close()
    }

    /// `roomScopedCommonTermFirstPage`: a term in 60% of the account's messages, scoped to one quiet room of 300
    /// messages, answers its first page within 100 ms warm and after a cold launch (a new store with fresh reader
    /// connections), because the room token makes FTS5 intersect inside the room's postings (attack
    /// R2-PERFORMANCE-05).
    @Test func roomScopedCommonTermFirstPage() async throws {
        // Arrange
        let seeded = try await MillionEventIndex.seed()
        let root = seeded.store.root
        let scope = SearchScope.rooms(SearchRooms(single: MillionEventIndex.quietRoom))
        let warmSession = SearchSession(readers: seeded.store.readers, damage: RecordingDamage())
        _ = try await warmSession.firstPage(SearchQuery(text: UserText("update"), scope: scope, sequence: 1))

        // Act
        let warm = try await Self.timed { try await warmSession.firstPage(SearchQuery(text: UserText("update"), scope: scope, sequence: 2)) }
        await seeded.store.close()
        let relaunched = try await SearchStore.open(root: root)
        let coldSession = SearchSession(readers: relaunched.readers, damage: RecordingDamage())
        let cold = try await Self.timed { try await coldSession.firstPage(SearchQuery(text: UserText("update"), scope: scope, sequence: 1)) }

        // Assert
        #expect(warm.duration < Self.budget, "warm scoped query took \(warm.duration)")
        #expect(cold.duration < Self.budget, "cold scoped query took \(cold.duration)")
        #expect(warm.hits == SearchSession.pageSize)
        #expect(warm.rooms == [MillionEventIndex.quietRoom])
        #expect(cold.hits == SearchSession.pageSize)
        await relaunched.close()
    }

    /// Runs one query and measures it.
    static func timed(_ query: () async throws -> SearchOutcome) async throws -> TimedPage {
        let clock = ContinuousClock()
        let start = clock.now
        let outcome = try await query()
        let duration = clock.now - start
        guard case .page(let page) = outcome else {
            throw SearchStoreError.superseded
        }
        return TimedPage(duration: duration, hits: page.hits.count, rooms: Set(page.hits.map(\.room)))
    }
}

/// One measured page.
struct TimedPage: Sendable {
    /// How long the query took.
    let duration: Duration
    /// Its hits.
    let hits: Int
    /// The rooms of its hits.
    let rooms: Set<RoomId>
}

/// A store whose index holds 1,000,000 documents: 999,700 spread over 200 busy rooms and 300 in one quiet room;
/// "update" is in 60% of all messages, "deploy" and "rollback" in about 10% each.
struct MillionEventIndex {
    /// The quiet room.
    static let quietRoom = TestIDs.room("quiet")

    /// The store.
    let store: SearchStore

    /// Seeds a fresh store.
    static func seed() async throws -> MillionEventIndex {
        let store = try await SearchStore.make(named: "million")
        let vocabulary = (0..<2_000).map { "word\($0)" }
        var generator = SeededGenerator(seed: 1_000_000)
        var cache = TokenCache()
        let busyRooms = (0..<200).map { TestIDs.room("busy\($0)") }
        let total = SearchBudgetTests.documentCount
        let quiet = SearchBudgetTests.quietCount
        var index = 0
        while index < total {
            let batch = (index..<min(index + 10_000, total)).map { number -> SeedDocument in
                let room = number % (total / quiet) == 0 && number / (total / quiet) < quiet ? quietRoom : busyRooms[number % busyRooms.count]
                var words = (0..<Int.random(in: 6...10, using: &generator)).map { _ in vocabulary.randomElement(using: &generator) ?? "word0" }
                if Double.random(in: 0..<1, using: &generator) < 0.6 { words.append("update") }
                if Double.random(in: 0..<1, using: &generator) < 0.1 { words.append("deploy") }
                if Double.random(in: 0..<1, using: &generator) < 0.1 { words.append("rollback") }
                return SeedDocument(number: number, room: room, text: words.shuffled(using: &generator).joined(separator: " "))
            }
            let key = try await store.read { snapshot throws(StoreFailure) in try snapshot.derivedKey(.searchIndex) }
            let rows = batch.map { document in
                SeedRow(document: document, tokens: cache.column(of: document.text, room: document.room, blind: BlindTokenizer(key: key)))
            }
            try await store.write { txn throws(StoreFailure) in
                for row in rows {
                    try MillionEventIndex.insert(row, in: &txn)
                }
            }
            index += batch.count
        }
        return MillionEventIndex(store: store)
    }

    /// Writes one document's rows as the projection writes them.
    private static func insert(_ row: SeedRow, in txn: inout WriteTransaction) throws(StoreFailure) {
        let roomNid = try txn.intern(row.document.room)
        let event = try txn.intern(TestIDs.event("m\(row.document.number)"), receivedIn: roomNid).nid
        let key = SearchDocKey(
            milliseconds: ClampedTimestamp(1_500_000_000_000 + Int64(row.document.number) * 250, receivedBy: SearchStore.receiveLimit), tie: 0)
        let sealed = try txn.seal(Array(row.document.text.utf8), column: SearchDocText.column, rowKey: SearchDocText.rowKey(event))
        try txn.execute(DocumentWrite.insert, Parameters(key.rawValue, event, roomNid, [UInt8](), sealed), effect: .bookkeeping)
        try txn.execute(IndexRowWrite.insert, Parameters(key.rawValue, row.tokens), effect: .bookkeeping)
    }
}

/// One generated document.
struct SeedDocument: Sendable {
    /// Its number, which orders it in time.
    let number: Int
    /// Its room.
    let room: RoomId
    /// Its text.
    let text: String
}

/// A document with its tokens column.
struct SeedRow: Sendable {
    /// The document.
    let document: SeedDocument
    /// The `tokens` column.
    let tokens: String
}

/// Blind tokens memoised per plaintext token: the corpus has a bounded vocabulary, so each distinct token is hashed
/// once.
struct TokenCache {
    /// Hashes seen so far.
    private var hashes: [SearchToken: String] = [:]
    /// Room tokens seen so far.
    private var rooms: [RoomId: String] = [:]

    /// The `tokens` column of `text` in `room`.
    mutating func column(of text: String, room: RoomId, blind: BlindTokenizer) -> String {
        let tokens = SearchTokenizer.documentTokens(of: SearchNormalizer.normalize(text))
        let missing = Array(tokens.filter { hashes[$0] == nil })
        for (token, hash) in zip(missing, blind.hash(missing)) {
            hashes[token] = hash.text
        }
        let roomToken = rooms[room] ?? blind.roomToken(room).text
        rooms[room] = roomToken
        return (tokens.compactMap { hashes[$0] } + [roomToken]).sorted().joined(separator: " ")
    }
}
