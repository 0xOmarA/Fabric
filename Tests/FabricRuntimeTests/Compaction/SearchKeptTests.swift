import FabricCore
import FabricProtocol
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The store's word on searchable messages whose event row is gone (DC 3.6 "search_kept"), through the compaction job
/// the runtime registers: eviction writes it in the chunk that deletes the event, a forgotten room's chunks delete it,
/// a redaction of the evicted message deletes it, an edit of the evicted original replaces it, and the event stored
/// again drops it; `SearchVouch` refuses every hit the store no longer vouches for.
@Suite(.scratchDirectory)
struct SearchKeptTests {
    /// The room.
    static let room = try! RoomId("!kept:example.org")

    /// 40 messages in sync batches of 5, read to the newest, evicted down to the newest 25: `$k0` to `$k14` go. Returns
    /// the store and the indexed content version of each message, read before the eviction.
    private static func evicted() async throws -> (CompactionStore, [String: [UInt8]]) {
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(5))
        try await store.join(room)
        let events = (0..<40).map { TestEvent.message("$k\($0)", body: "k word\($0)", at: 1_700_000_100_000 + Int64($0)) }
        try await store.syncBatches(events, prefix: "k", in: room)
        try await store.read(upTo: try EventId("$k39"), in: room)
        try await store.endGapWork()
        var versions: [String: [UInt8]] = [:]
        for index in 0..<40 {
            let id = "$k\(index)"
            versions[id] = try await store.read { snapshot throws(StoreFailure) in
                try snapshot.query(IndexedVersionProbe.ofEvent, id).first?.bytes
            }
        }
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 25)))
        return (store, versions)
    }

    /// The `search_kept` row of `id`, if any.
    private static func fact(_ store: CompactionStore, _ id: String) async throws -> SearchKeptFact? {
        let event = try EventId(id)
        return try await store.read { snapshot throws(StoreFailure) in try SearchKeptRows.fact(of: event, in: snapshot) }
    }

    /// The store's verdict on a record of `id` in `room` (this suite's room unless named) at `version`.
    private static func verdict(_ store: CompactionStore, _ id: String, _ version: [UInt8]?, in room: RoomId = Self.room) async throws
        -> SearchVouch.Verdict
    {
        let event = try EventId(id)
        let recordVersion = version ?? []
        return try await store.read { snapshot throws(StoreFailure) in
            try SearchVouch.check(event, of: room, recordVersion: recordVersion, in: snapshot)
        }
    }

    /// Whether the store lets the room's hits be shown.
    private static func conversationShown(_ store: CompactionStore) async throws -> Bool {
        try await store.read { snapshot throws(StoreFailure) in try SearchVouch.conversationShown(Self.room, in: snapshot) }
    }

    /// Every evicted message that was searchable keeps a row at its indexed version, in its room; a kept message has
    /// none. Fails if eviction wrote no row (an evicted message could then never be vouched for, or be shown unchecked).
    @Test func evictionKeepsTheStoresWordOnEveryEvictedMessage() async throws {
        // Arrange
        let (store, versions) = try await Self.evicted()
        let roomNid = try await store.read { snapshot throws(StoreFailure) in try snapshot.lookup(Self.room) }

        // Act
        var facts: [String: SearchKeptFact] = [:]
        for index in 0..<40 {
            facts["$k\(index)"] = try await Self.fact(store, "$k\(index)")
        }

        // Assert
        #expect(try await store.count(.keptRows) == 15)
        for index in 0..<15 {
            let id = "$k\(index)"
            let version = try #require(versions[id])
            #expect(facts[id]?.version == SearchModule.keptVersion(version), "\(id)")
            #expect(facts[id]?.state == .current, "\(id)")
            #expect(InternLookup.interned(try #require(facts[id]?.room)) == roomNid, "\(id)")
        }
        #expect((15..<40).allSatisfy { facts["$k\($0)"] == nil })
        await store.release()
    }

    /// Forgetting the room leaves no row: its chunks delete the rows of messages evicted before. Fails if the
    /// participant's forgotten-room step did not delete them.
    @Test func forgottenRoomLeavesNoKeptRow() async throws {
        // Arrange
        let (store, _) = try await Self.evicted()
        try #require(try await store.count(.keptRows) == 15)

        // Act
        try await store.forget(Self.room)
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 25)))

        // Assert
        #expect(try await store.count(.keptRows) == 0)
        await store.release()
    }

    /// The conversation half of the vouch: a forgotten conversation shows nothing from the transaction that records the
    /// forget, while its kept rows still vouch for the messages, and once the compaction job has finished, its kept rows
    /// are gone, so the message half refuses its evicted hit too. Fails if `SearchVouch.conversationShown` reads a mark
    /// the forget does not write (a job name parted from `CompactionJob.name`), or the job removes the mark before the
    /// rows.
    @Test func forgottenConversationShowsNothingFromTheForgetOn() async throws {
        // Arrange
        let (store, versions) = try await Self.evicted()
        let shownBefore = try await Self.conversationShown(store)

        // Act
        try await store.forget(Self.room)
        let shownWhileForgetting = try await Self.conversationShown(store)
        let messageWhileForgetting = try await Self.verdict(store, "$k3", versions["$k3"])
        try await store.drain(store.job(policy: CompactionStore.policy(kept: 25)))
        let shownAfter = try await Self.conversationShown(store)
        let messageAfter = try await Self.verdict(store, "$k3", versions["$k3"])

        // Assert
        #expect(shownBefore)
        #expect(!shownWhileForgetting)
        #expect(messageWhileForgetting == .shown)
        #expect(shownAfter)
        #expect(messageAfter == .notShown(.unknown))
        await store.release()
    }

    /// A record that names another conversation than the store's is refused, for a message the store holds and for an
    /// evicted one alike, also when that conversation is one the person is in. Fails if either half compares only the
    /// event and its version (a record moved to the wrong conversation would be shown there, past that
    /// conversation's own check).
    @Test func recordInAnotherConversationIsRefused() async throws {
        // Arrange
        let (store, versions) = try await Self.evicted()
        let other = try RoomId("!other:example.org")
        try await store.join(other)

        // Act
        let evicted = try await Self.verdict(store, "$k3", versions["$k3"], in: other)
        let held = try await Self.verdict(store, "$k30", versions["$k30"], in: other)
        let neverSeen = try await Self.verdict(store, "$k30", versions["$k30"], in: try RoomId("!unseen:example.org"))
        let own = try await Self.verdict(store, "$k30", versions["$k30"])

        // Assert
        #expect(evicted == .notShown(.otherConversation))
        #expect(held == .notShown(.otherConversation))
        #expect(neverSeen == .notShown(.otherConversation))
        #expect(own == .shown)
        await store.release()
    }

    /// A redaction of an evicted message deletes its row in the transaction that records the redaction; another
    /// evicted message keeps its row. Fails if a redaction of a target the store does not hold left its row (the
    /// redacted text would stay vouched for).
    @Test func redactionOfAnEvictedMessageDeletesItsRow() async throws {
        // Arrange
        let (store, _) = try await Self.evicted()
        try await store.syncBatches([TestEvent.redaction("$r1", of: "$k3", at: 1_700_000_200_000)], prefix: "r", in: Self.room)
        let redaction = try EventId("$r1")

        // Act
        try await store.write { txn throws(StoreFailure) in
            _ = try RedactionCascade(eraser: NoStoredPayloads()).settle(
                stored: [redaction], room: Self.room, rules: KnownRoomVersion.v11.rules, in: &txn)
        }

        // Assert
        #expect(try await Self.fact(store, "$k3") == nil)
        #expect(try await Self.fact(store, "$k4") != nil)
        await store.release()
    }

    /// An edit of an evicted original moves the row to the edit's version and marks it replaced. Fails if the edit left
    /// the original's version vouched for (the old text would stay findable after the edit).
    @Test func editOfAnEvictedOriginalReplacesItsRow() async throws {
        // Arrange
        let (store, _) = try await Self.evicted()

        // Act
        try await store.syncBatches(
            [TestEvent.edit("$e1", of: "$k5", body: "changed", at: 1_700_000_200_000)], prefix: "e", in: Self.room)

        // Assert
        let fact = try await Self.fact(store, "$k5")
        #expect(fact?.state == .replaced)
        #expect(fact?.version == SearchKeptRows.editVersion(of: try EventId("$e1")))
        #expect(try await Self.fact(store, "$k6")?.state == .current)
        await store.release()
    }

    /// Once the writer indexed the edit's text under the edit's version, it confirms the row, which the store then
    /// vouches for at that version; confirming at another version changes nothing. Fails if a confirmation at a stale
    /// version made the row current (an older text would be vouched for after a newer edit).
    @Test func confirmingTheEditsVersionMakesTheRowCurrent() async throws {
        // Arrange
        let (store, _) = try await Self.evicted()
        try await store.syncBatches(
            [TestEvent.edit("$e1", of: "$k5", body: "changed", at: 1_700_000_200_000)], prefix: "e", in: Self.room)
        let original = try EventId("$k5")
        let edited = SearchKeptRows.editVersion(of: try EventId("$e1"))
        let stale = SearchKeptRows.editVersion(of: try EventId("$e0"))

        // Act
        try await store.write { txn throws(StoreFailure) in try SearchKeptRows.confirm(original, version: stale, in: &txn) }
        let afterStale = try await Self.fact(store, "$k5")
        try await store.write { txn throws(StoreFailure) in try SearchKeptRows.confirm(original, version: edited, in: &txn) }
        let afterConfirm = try await Self.fact(store, "$k5")
        let verdict = try await Self.verdict(store, "$k5", edited)

        // Assert
        #expect(afterStale?.state == .replaced)
        #expect(afterConfirm?.state == .current)
        #expect(verdict == .shown)
        await store.release()
    }

    /// A page that brings the evicted messages back drops their rows: the event rows vouch again. Fails if a stored
    /// event kept its row (two authorities that could disagree).
    @Test func eventStoredAgainDropsItsRow() async throws {
        // Arrange
        let (store, _) = try await Self.evicted()
        let gap = try #require(try await store.main(of: Self.room).first?.gap)
        let returning = (0..<15).reversed().map { TestEvent.message("$k\($0)", body: "k word\($0)", at: 1_700_000_100_000 + Int64($0)) }

        // Act
        _ = try await store.page(returning, into: GapID(gap), end: "k-back", in: Self.room)

        // Assert
        #expect(try await store.count(.keptRows) == 0)
        await store.release()
    }

    /// A chunk that fails before its commit (as a power cut or a crash there does) leaves every event stored and no
    /// row; the next run writes both. The event's deletion and its row are one transaction, so no instant has an
    /// evicted searchable message without its row. The crash matrix (`CompactionCrashTests`) checks the same at every
    /// chunk through its fingerprint's kept-row count.
    @Test func eventDeletionAndItsRowAreOneTransaction() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(5))
        try await store.join(Self.room)
        let events = (0..<40).map { TestEvent.message("$k\($0)", body: "k word\($0)", at: 1_700_000_100_000 + Int64($0)) }
        try await store.syncBatches(events, prefix: "k", in: Self.room)
        try await store.read(upTo: try EventId("$k39"), in: Self.room)
        try await store.endGapWork()
        let job = store.job(policy: CompactionStore.policy(kept: 25))
        let eventsBefore = try await store.count(.events)

        // Act
        let failed = try await store.failNextChunk(of: job)
        let afterFailure = (try await store.count(.events), try await store.count(.keptRows))
        try await store.drain(job)

        // Assert
        #expect(failed)
        #expect(afterFailure.0 == eventsBefore)
        #expect(afterFailure.1 == 0)
        #expect(try await store.count(.keptRows) == 15)
        await store.release()
    }

    /// A search file older than the store (a restored copy, a record from before an edit): the store refuses the stale
    /// record of a stored message and of an evicted one, and shows the current ones. Fails if the check trusted the
    /// record's version.
    @Test func olderSearchFileShowsNothingTheStoreNoLongerVouchesFor() async throws {
        // Arrange
        let (store, versions) = try await Self.evicted()
        try await store.syncBatches(
            [TestEvent.edit("$e30", of: "$k30", body: "now", at: 1_700_000_200_000), TestEvent.edit("$e7", of: "$k7", body: "now", at: 1_700_000_200_001)],
            prefix: "e", in: Self.room)

        // Act
        let storedStale = try await Self.verdict(store, "$k30", versions["$k30"])
        let evictedStale = try await Self.verdict(store, "$k7", versions["$k7"])
        let storedCurrent = try await Self.verdict(store, "$k31", versions["$k31"])
        let evictedCurrent = try await Self.verdict(store, "$k8", versions["$k8"])

        // Assert
        #expect(storedStale == .notShown(.otherVersion))
        #expect(evictedStale == .notShown(.keptOtherVersion))
        #expect(storedCurrent == .shown)
        #expect(evictedCurrent == .shown)
        await store.release()
    }

    /// A path that wrote no outbox row: the store redacted a stored message and one evicted message, and the search
    /// file was never told. The store refuses both records. Fails if the check did not read the redaction from the store.
    @Test func missedOutboxRowShowsNothingRedacted() async throws {
        // Arrange
        let (store, versions) = try await Self.evicted()
        try await store.syncBatches(
            [TestEvent.redaction("$r30", of: "$k30", at: 1_700_000_200_000), TestEvent.redaction("$r9", of: "$k9", at: 1_700_000_200_001)],
            prefix: "r", in: Self.room)
        let redactions = [try EventId("$r30"), try EventId("$r9")]
        try await store.write { txn throws(StoreFailure) in
            _ = try RedactionCascade(eraser: NoStoredPayloads()).settle(
                stored: redactions, room: Self.room, rules: KnownRoomVersion.v11.rules, in: &txn)
        }

        // Act
        let stored = try await Self.verdict(store, "$k30", versions["$k30"])
        let evicted = try await Self.verdict(store, "$k9", versions["$k9"])

        // Assert
        #expect(stored == .notShown(.redacted))
        #expect(evicted == .notShown(.unknown))
        await store.release()
    }
}

/// A content version as a row.
private struct VersionRow: SQLRowDecodable, Sendable {
    /// The bytes.
    let bytes: [UInt8]

    /// Decodes the version.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        bytes = try row.blob(0)
    }
}

/// The content version the search index holds for an event, by its ID.
private enum IndexedVersionProbe: StoreQuery {
    /// By event ID.
    case ofEvent

    /// The event ID.
    typealias Bindings = String
    /// The version.
    typealias Row = VersionRow

    /// The SQL.
    var sql: StaticString {
        "SELECT d.content_version FROM search_doc AS d JOIN event_ref AS r ON r.event_nid = d.event_nid WHERE r.event_id = ?1"
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}
