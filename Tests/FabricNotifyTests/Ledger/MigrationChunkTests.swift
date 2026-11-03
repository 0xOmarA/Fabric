import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// `notificationPathCorrectAtEveryMigrationChunk` (DC 2.6, PN 1.4): a data job over rows the notification path
/// reads declares `consumersCorrectMeanwhile`, so a job killed and resumed at every chunk boundary leaves the
/// ledger, the counts and the notification decisions exactly as a store without the job (R2-INTEGRITY-14).
@Suite(.scratchDirectory)
struct MigrationChunkTests {
    /// The sender.
    static let alice = try! UserId("@alice:example.org")
    /// The room.
    static let room = try! RoomId("!migrating:example.org")

    /// The batches of the scenario: five live batches of three events, every third one mentioning the user.
    static let batches: [[TestEvent]] = (0..<5).map { batch in
        (0..<3).map { index in
            let number = batch * 3 + index
            return TestEvent.text("$m\(number)", from: alice, "message \(number)", age: 1_000, mentions: number % 3 == 0 ? [LedgerFixture.me] : [])
        }
    }

    /// A store's observable notification state: each event's candidate state, every presented identifier with its
    /// state and text, and the room's counts.
    struct Observed: Equatable {
        /// Candidate states by event.
        let candidates: [String: String]
        /// Presented rows as `subject state revision text`.
        let presented: [String]
        /// Notify and highlight counts.
        let counts: [Int]
    }

    /// What a fixture shows, read in one snapshot.
    static func observe(_ fixture: LedgerFixture) async throws -> Observed {
        let events = batches.flatMap(\.self)
        let ids = events.map(\.id)
        let read = try await fixture.read { snapshot throws(StoreFailure) in
            CountedView(view: try LedgerView(rooms: [room], events: ids, in: snapshot), counts: [try UnreadRead.counts(of: room, account: LedgerFixture.me, in: snapshot)])
        }
        let view = read.view
        var candidates: [String: String] = [:]
        for event in events {
            candidates[event.id.rawValue] = String(describing: view.candidate(room, event.id)?.state)
        }
        let presented = view.presented.map { row in
            "\(String(describing: try? row.row.identifier.parts.subject)) \(row.row.state) \(row.row.revision) \(String(describing: row.request?.text))"
        }
        guard case .counted(let totals)? = read.counts.first else {
            return Observed(candidates: candidates, presented: presented, counts: [])
        }
        return Observed(candidates: candidates, presented: presented, counts: [totals.total.notify.value, totals.total.highlight.value])
    }

    /// The same live batches and receipts applied to two stores, one of which runs a data job that rewrites every
    /// event's stored bytes into another (equivalent) representation, one chunk between batches, its owner killed
    /// and resumed at every chunk boundary: both stores end with the same candidates, presented rows and counts,
    /// and the job ran to completion.
    @Test func notificationPathCorrectAtEveryMigrationChunk() async throws {
        // Arrange
        var migrating = try await LedgerFixture.make()
        let reference = try await LedgerFixture.make()
        for fixture in [migrating, reference] {
            try await fixture.createRoom(Self.room, members: [Self.alice, try UserId("@bob:example.org")])
            try await fixture.sync(Self.room, Self.batches[0], origin: LedgerOrigins.live(since: "b0"))
        }
        let job = DataMigrationJob(ReorderedEventBytes())
        try await migrating.write(.job(DataMigrationJob<ReorderedEventBytes>.name, .random())) { txn throws(StoreFailure) in
            try txn.startMigrationJob(ReorderedEventBytes.id, total: 15)
        }

        // Act
        var chunks = 0
        for (index, batch) in Self.batches.enumerated().dropFirst() {
            let planning = try await migrating.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
            if case .chunk(let plan) = planning {
                let output = try await job.compute(plan)
                _ = try await migrating.write(.job(DataMigrationJob<ReorderedEventBytes>.name, .random())) { txn throws(StoreFailure) in try job.commit(output, in: &txn) }
                chunks += 1
            }
            migrating = try await migrating.reopened()
            for fixture in [migrating, reference] {
                try await fixture.sync(Self.room, batch, origin: LedgerOrigins.live(since: "b\(index)"))
                if index % 2 == 0 {
                    try await fixture.receipt(Self.room, at: batch[0].id)
                }
            }
        }
        while case .chunk(let plan) = try await migrating.read({ snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }) {
            let output = try await job.compute(plan)
            _ = try await migrating.write(.job(DataMigrationJob<ReorderedEventBytes>.name, .random())) { txn throws(StoreFailure) in try job.commit(output, in: &txn) }
            chunks += 1
        }
        let migrated = try await Self.observe(migrating)
        let expected = try await Self.observe(reference)
        let rewritten = try await migrating.read { snapshot throws(StoreFailure) in try snapshot.query(TestRewrittenQuery.count, NoBindings()).first ?? 0 }

        // Assert
        #expect(migrated == expected)
        #expect(chunks >= 4)
        #expect(rewritten == 15)
        #expect(migrated.counts.count == 2)
        await migrating.release()
        await reference.release()
    }
}

/// A data migration that rewrites each stored event's bytes with its top-level members in reverse order: the old and
/// the new bytes are the same JSON object, so every reader is correct at every chunk boundary.
struct ReorderedEventBytes: DataMigration {
    /// `reorderedEventBytes`.
    static let id = DataMigrationJobID("reorderedEventBytes")
    /// Readers decode both representations.
    static let readiness = DataJobReadiness.consumersCorrectMeanwhile

    /// Every stored event.
    func estimateTotal(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64 {
        try txn.query(TestRewrittenQuery.total, NoBindings()).first ?? 0
    }

    /// Rewrites the next event after the cursor; finishes when none is left.
    func migrateChunk(after cursor: MigrationCursor, in txn: inout WriteTransaction) throws(StoreFailure) -> DataMigrationChunk {
        let after: Int64 =
            switch cursor.key {
            case .after(let key): key
            case .beforeFirst, .notAKey: 0
            }
        let rows = try txn.query(TestEventBytesQuery.after, after)
        for row in rows {
            guard let root = try? JSONDocument.parse(row.raw).root, let members = try? root.members() else {
                continue
            }
            var reordered: [JSONObject.Member] = []
            for member in members.reversed() {
                guard let value = try? member.value.value() else {
                    continue
                }
                reordered.append(JSONObject.Member(key: member.key, value: value))
            }
            try txn.execute(TestEventBytesWrite.raw, Parameters(JSONValue.object(JSONObject(members: reordered)).encoded(), row.nid), effect: .bookkeeping)
        }
        guard let last = rows.last else {
            return .finished(processed: 0)
        }
        return .advanced(to: MigrationCursor(after: last.nid), processed: Int64(rows.count))
    }
}

/// One event's bytes.
struct TestEventBytes: Sendable, SQLRowDecodable {
    /// The event.
    let nid: Int64
    /// Its bytes.
    let raw: [UInt8]

    /// Decodes `event_nid, raw`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        nid = try row.int64(0)
        raw = try row.blob(1)
    }
}

/// Reads events after a cursor.
enum TestEventBytesQuery: StoreQuery {
    /// The next event.
    case after

    /// The cursor's event nid.
    typealias Bindings = Int64
    /// One event.
    typealias Row = TestEventBytes

    /// The SQL.
    var sql: StaticString { "SELECT event_nid, raw FROM event WHERE event_nid > ?1 ORDER BY event_nid LIMIT 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Rewrites one event's bytes.
enum TestEventBytesWrite: StoreStatement {
    /// The bytes.
    case raw

    /// Bytes and event.
    typealias Bindings = Parameters<[UInt8], Int64>

    /// The SQL.
    var sql: StaticString { "UPDATE event SET raw = ?1, raw_size = length(?1) WHERE event_nid = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Counts events.
enum TestRewrittenQuery: StoreQuery {
    /// Events whose bytes start with the reordered last member (`"unsigned"` or `"content"` first).
    case count
    /// Every event.
    case total

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .count: "SELECT count(*) FROM event WHERE substr(raw, 1, 10) = CAST('{\"unsigned' AS BLOB) OR substr(raw, 1, 9) = CAST('{\"content' AS BLOB)"
        case .total: "SELECT count(*) FROM event"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
