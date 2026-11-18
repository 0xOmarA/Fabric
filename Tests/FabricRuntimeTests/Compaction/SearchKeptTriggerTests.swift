import FabricCore
import FabricProtocol
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// When eviction leaves a `search_kept` row and when it waits (`SearchKeptTrigger`, DC 3.6 "search_kept"), through the
/// compaction job the runtime registers: the rule reads the store's own rows, so it keeps exactly what today's rule
/// keeps wherever the old index holds the message, still holds once `search` 4 drops the old index, and keeps every
/// message in place that the search file may not hold yet.
@Suite(.scratchDirectory)
struct SearchKeptTriggerTests {
    /// The room.
    static let room = try! RoomId("!trigger:example.org")

    /// 40 messages in sync batches of 5, read to the newest; the 11th is redacted. Eviction down to the newest 25
    /// takes `$t0` to `$t14` (and the redaction stays with the newest).
    private static func stored() async throws -> CompactionStore {
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(5))
        try await store.join(room)
        let events = (0..<40).map { TestEvent.message("$t\($0)", body: "t word\($0)", at: 1_700_000_100_000 + Int64($0)) }
        try await store.syncBatches(events, prefix: "t", in: room)
        try await store.syncBatches([TestEvent.redaction("$r10", of: "$t10", at: 1_700_000_200_000)], prefix: "r", in: room)
        let redaction = try EventId("$r10")
        try await store.write { txn throws(StoreFailure) in
            _ = try RedactionCascade(eraser: NoStoredPayloads()).settle(stored: [redaction], room: room, rules: KnownRoomVersion.v11.rules, in: &txn)
        }
        try await store.read(upTo: try EventId("$r10"), in: room)
        try await store.endGapWork()
        return store
    }

    /// The compaction job that evicts down to the newest 25 events, a run due at every commit (a run that could not
    /// get under the budget otherwise keeps the next one quiet until the store has grown).
    private static func evict(_ store: CompactionStore) async throws {
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 25, periodCommits: 1)))
    }

    /// The rows each rule would write for every message, read before any eviction: today's (the old index's text
    /// document) and the trigger's (the event's own type and content version).
    private static func rules(_ store: CompactionStore) async throws -> [String: (old: [UInt8]?, new: [UInt8]?)] {
        let events = try (0..<40).map { try EventId("$t\($0)") }
        return try await store.write { txn throws(StoreFailure) in
            var rules: [String: (old: [UInt8]?, new: [UInt8]?)] = [:]
            for event in events {
                guard case .interned(let reference) = try txn.lookup(event) else {
                    continue
                }
                rules[event.rawValue] = (
                    try SearchKeptTrigger.oldIndexVersion(of: reference.nid, in: txn),
                    try SearchKeptTrigger.keptVersion(of: reference.nid, in: txn)
                )
            }
            return rules
        }
    }

    /// The effective content version of each message, the version a search record of it is written at.
    private static func effectiveVersions(_ store: CompactionStore) async throws -> [String: [UInt8]] {
        var versions: [String: [UInt8]] = [:]
        for index in 0..<40 {
            let id = "$t\(index)"
            versions[id] = try await store.read { snapshot throws(StoreFailure) in
                try snapshot.query(EffectiveVersionProbe.ofEvent, id).first
            }
        }
        return versions
    }

    /// The search coverage of the room, as a page reports it.
    private static func coverage(_ store: CompactionStore) async throws -> SearchCoverage? {
        try await store.read { snapshot throws(StoreFailure) in
            try SearchCoverageReading.coverage(of: SearchRooms(single: Self.room), in: snapshot)[Self.room]
        }
    }

    /// Whether the store holds `id`'s event row.
    private static func isStored(_ store: CompactionStore, _ id: String) async throws -> Bool {
        try await store.read { snapshot throws(StoreFailure) in try !snapshot.query(StoredEventProbe.ofEvent, id).isEmpty }
    }

    /// The store's verdict on a record of `id` at `version`.
    private static func verdict(_ store: CompactionStore, _ id: String, _ version: [UInt8]?) async throws -> SearchVouch.Verdict {
        let event = try EventId(id)
        let recordVersion = version ?? []
        return try await store.read { snapshot throws(StoreFailure) in
            try SearchVouch.check(event, of: Self.room, recordVersion: recordVersion, in: snapshot)
        }
    }

    /// Wherever the old index holds a message with text, the trigger keeps the same version as today's rule, and a
    /// redacted message gets no row from the trigger; after the eviction the kept rows are exactly the trigger's for the
    /// evicted messages and none for the stored ones. Fails if the trigger read another version than the indexed one,
    /// kept a redacted message, or eviction wrote rows by another rule.
    @Test func bothRulesKeepTheSameRowsWhereBothIndexesHoldTheMessage() async throws {
        // Arrange
        let store = try await Self.stored()
        let rules = try await Self.rules(store)

        // Act
        try await Self.evict(store)
        var kept: [String: SearchKeptFact] = [:]
        var stored: Set<String> = []
        for index in 0..<40 {
            let id = "$t\(index)"
            let event = try EventId(id)
            kept[id] = try await store.read { snapshot throws(StoreFailure) in try SearchKeptRows.fact(of: event, in: snapshot) }
            if try await Self.isStored(store, id) {
                stored.insert(id)
            }
        }

        // Assert
        let bothHold = rules.filter { $0.value.old != nil }
        let evicted = Set(rules.keys).subtracting(stored)
        #expect(bothHold.count >= 39)
        #expect(bothHold.filter { $0.key != "$t10" }.allSatisfy { $0.value.new == $0.value.old })
        #expect(rules["$t10"].map { $0.new == nil } == true)
        #expect(evicted.contains("$t0") && evicted.contains("$t10") && stored.contains("$t39"))
        #expect(evicted.filter { $0 != "$t10" }.allSatisfy { kept[$0]?.version == (rules[$0]?.new).map(SearchModule.keptVersion) })
        #expect(kept["$t10"] == nil)
        #expect(stored.allSatisfy { kept[$0] == nil })
        await store.release()
    }

    /// Once `search` 4 has dropped the old index's tables, eviction still runs and still keeps its rows, so a record
    /// of an evicted message at its version is shown; the old index's merge step finds nothing to do. Fails if the
    /// trigger or eviction read `search_doc` (the chunk would fail), or no row were kept (the record would be refused).
    @Test func evictionAfterTheOldIndexIsDroppedStillVouchesForTheMessage() async throws {
        // Arrange
        let store = try await Self.stored()
        let versions = try await Self.effectiveVersions(store)
        try await store.write { txn throws(StoreFailure) in
            for table in OldIndexDrop.allCases {
                try txn.execute(table, NoBindings(), effect: .bookkeeping)
            }
        }

        // Act
        try await Self.evict(store)
        let evicted = try await Self.isStored(store, "$t3")
        let verdict = try await Self.verdict(store, "$t3", versions["$t3"])
        let kept = try await store.count(.keptRows)

        // Assert
        #expect(!evicted)
        #expect(verdict == .shown)
        #expect(kept > 0)
        await store.release()
    }

    /// With a search file whose move has not finished, no message is evicted; once it has, a message whose outbox row
    /// is newer than the file's applied commit stays in place (with its page, which only leaves whole); once that is
    /// applied, the trigger holds it no longer (whether the walk can then take it is the walk's own rule: a page whose
    /// later part went ends at a gap, not at a boundary). Fails if a message the file may not hold yet were evicted (its text would be lost to
    /// search for good).
    @Test func messagesTheSearchFileMayNotHoldYetStayInPlace() async throws {
        // Arrange
        let store = try await Self.stored()
        let salt: [UInt8] = Array(repeating: 7, count: 16)
        let waiting = try EventId("$t3")
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(SearchStateBlobWrite.value, Parameters(SearchStateKey.salt.rawValue, salt), effect: .bookkeeping)
            try txn.execute(SearchStateIntegerWrite.value, Parameters(SearchStateKey.appliedCommit.rawValue, Int64(1)), effect: .bookkeeping)
            try txn.execute(OutboxWrite.upsert, Parameters("$t3", Self.room.rawValue, Int64(1_000)), effect: .bookkeeping)
        }

        // Act
        try await Self.evict(store)
        let whileMoving = (try await store.count(.keptRows), try await Self.isStored(store, "$t0"))
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(SearchStateBlobWrite.value, Parameters(SearchStateKey.moved.rawValue, salt), effect: .bookkeeping)
        }
        try await Self.evict(store)
        let whilePending = try await Self.isStored(store, "$t3")
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(SearchStateIntegerWrite.value, Parameters(SearchStateKey.appliedCommit.rawValue, Int64(1_000)), effect: .bookkeeping)
        }
        let waited = try await store.write { txn throws(StoreFailure) in
            guard case .interned(let reference) = try txn.lookup(waiting) else {
                return Set<EventNid>()
            }
            return try SearchKeptTrigger.held(among: [reference.nid], in: txn)
        }

        // Assert
        #expect(whileMoving.0 == 0)
        #expect(whileMoving.1)
        #expect(whilePending)
        #expect(waited.isEmpty)
        await store.release()
    }

    /// No wait holds eviction back for ever: a search file whose move never finishes (stalled, thrown away after damage,
    /// or one that cannot be opened) keeps its messages in place only while the store is within the allowance past its
    /// budget; past it, eviction takes them like any other, still keeping their rows. Fails if a wait held the store's
    /// growth past the allowance.
    @Test func pastTheBudgetsAllowanceEvictionTakesWhatTheSearchFileWaitsFor() async throws {
        // Arrange
        let store = try await Self.stored()
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(SearchStateBlobWrite.value, Parameters(SearchStateKey.salt.rawValue, Array(repeating: UInt8(7), count: 16)), effect: .bookkeeping)
        }

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 25, waitAllowancePercent: 25)))
        let evicted = try await !Self.isStored(store, "$t0")
        let kept = try await store.count(.keptRows)

        // Assert
        #expect(evicted)
        #expect(kept > 0)
        await store.release()
    }
}

extension SearchKeptTriggerTests {
    /// Eviction past the budget's allowance takes messages the search file did not hold yet, and the conversation's
    /// coverage records each of them at once: it stops claiming completeness, while an ordinary eviction (no search
    /// file waited) records none. Fails if such an eviction left the ordinary row, which no coverage counts (search
    /// would miss those messages without saying so).
    @Test func anEvictionPastTheAllowanceRecordsWhatSearchCannotReach() async throws {
        // Arrange
        let waited = try await Self.stored()
        let ordinary = try await Self.stored()
        try await waited.write { txn throws(StoreFailure) in
            try txn.execute(SearchStateBlobWrite.value, Parameters(SearchStateKey.salt.rawValue, Array(repeating: UInt8(7), count: 16)), effect: .bookkeeping)
        }

        // Act
        try await waited.drain(waited.job(policy: CompactionStore.policy(kept: 25, waitAllowancePercent: 25)))
        try await ordinary.drain(ordinary.job(policy: CompactionStore.policy(kept: 25, waitAllowancePercent: 25)))
        let waitedCoverage = try #require(try await Self.coverage(waited))
        let ordinaryCoverage = try #require(try await Self.coverage(ordinary))
        let waitedRows = try await waited.count(.keptRows)

        // Assert
        #expect(waitedCoverage.unreachable > 0)
        #expect(waitedCoverage.unreachable == Int(waitedRows))
        #expect(!waitedCoverage.isComplete)
        #expect(ordinaryCoverage.unreachable == 0)
        await waited.release()
        await ordinary.release()
    }

    /// A page that brings the messages back closes what eviction left unreachable: once stored again they are indexed,
    /// their rows go, and the coverage counts none. Fails if a message brought back kept its `notInFile` row (the
    /// conversation would stay incomplete for good).
    @Test func aPageThatBringsTheMessagesBackClosesTheGap() async throws {
        // Arrange
        let store = try await Self.stored()
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(SearchStateBlobWrite.value, Parameters(SearchStateKey.salt.rawValue, Array(repeating: UInt8(7), count: 16)), effect: .bookkeeping)
        }
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 25, waitAllowancePercent: 25)))
        let before = try #require(try await Self.coverage(store)).unreachable
        let gap = try #require(try await store.main(of: Self.room).first?.gap)
        var returning: [TestEvent] = []
        for index in (0..<40).reversed() {
            if try await !Self.isStored(store, "$t\(index)") {
                returning.append(TestEvent.message("$t\(index)", body: "t word\(index)", at: 1_700_000_100_000 + Int64(index)))
            }
        }

        // Act
        _ = try await store.page(returning, into: GapID(gap), end: "t-back", in: Self.room)
        let after = try #require(try await Self.coverage(store)).unreachable

        // Assert
        #expect(before > 0)
        #expect(after == 0)
        await store.release()
    }

    /// A conversation is complete only when its history reaches the start, nothing waits, and eviction took no message
    /// search cannot reach. Fails if `unreachable` were left out of the claim.
    @Test func coverageWithUnreachableMessagesIsNeverComplete() {
        // Arrange
        let reaching = SearchCoverage(history: .reachesRoomStart, waitingForKeys: 0, indexing: 0, unindexable: 0)

        // Act
        let unreachable = SearchCoverage(history: .reachesRoomStart, waitingForKeys: 0, indexing: 0, unindexable: 0, unreachable: 1)

        // Assert
        #expect(reaching.isComplete)
        #expect(!unreachable.isComplete)
    }
}

/// The old index's tables, as `search` 4 drops them.
private enum OldIndexDrop: StoreStatement, CaseIterable {
    /// The full-text table.
    case fullText
    /// The documents.
    case documents
    /// The pending rows.
    case pending

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .fullText: "DROP TABLE search_fts"
        case .documents: "DROP TABLE search_doc"
        case .pending: "DROP TABLE search_pending"
        }
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// One blob value of `search_state`.
private enum SearchStateBlobWrite: StoreStatement {
    /// By key.
    case value

    /// The key and the value.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO search_state (key, value) VALUES (?1, ?2)" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// One integer value of `search_state`.
private enum SearchStateIntegerWrite: StoreStatement {
    /// By key.
    case value

    /// The key and the value.
    typealias Bindings = Parameters<String, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO search_state (key, value) VALUES (?1, ?2)" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// An outbox upsert row the search file has not applied yet.
private enum OutboxWrite: StoreStatement {
    /// An upsert.
    case upsert

    /// The event ID, the room ID and the store commit that wrote it.
    typealias Bindings = Parameters<String, String, Int64>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO search_outbox (change, event_id, room_id, content_version, written_commit) VALUES (1, ?1, ?2, x'00', ?3)"
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// The effective content version of an event, by its ID.
private enum EffectiveVersionProbe: StoreQuery {
    /// By event ID.
    case ofEvent

    /// The event ID.
    typealias Bindings = String
    /// The version.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString {
        "SELECT f.content_version FROM event_effective AS f JOIN event_ref AS r ON r.event_nid = f.event_nid WHERE r.event_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether the store holds an event's row, by its ID.
private enum StoredEventProbe: StoreQuery {
    /// By event ID.
    case ofEvent

    /// The event ID.
    typealias Bindings = String
    /// A hit.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT 1 FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid WHERE r.event_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
