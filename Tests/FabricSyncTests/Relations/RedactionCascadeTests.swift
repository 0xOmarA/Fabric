import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The primary writes of a redaction through the real event writers (DC 8.7 steps 2 and 4).
///
/// The expected redacted bytes come from `RoomVersionRules.redact` on the received event, and the expected
/// encryption values from DC 9.4's table; the store values are read back from the committed rows.
@Suite(.scratchDirectory)
struct RedactionCascadeTests {
    /// A target that `TimelineMerge.apply` stores in a later commit than its redaction (here as the
    /// `/context` island of a permalink) is committed in its redacted form with `redacted_by` naming the
    /// earlier redaction, and the relations rows stay equal to a rebuild.
    @Test func targetMergedThroughTimelineAfterItsRedactionIsStoredRedacted() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("late-target")
        let rules = fixture.rules
        let target = TestEvent.message("late-target", "words that were taken back")
        let redaction = TestEvent.redaction("early-redaction", of: "late-target")
        let expected = try rules.redact(try JSONDocument.parse(target.raw).root).encoded()
        let edges = try CascadeBatch.syncEdges
        let syncBatch = try CascadeBatch.sync([redaction], room: room)
        let contextBatch = try CascadeBatch.context([target], room: room)
        let earlier = try await SchemaFixture.write(fixture.writer) { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(room, &txn)
            let evidence = ContinuityEvidence.ofSync(edges, eventCount: 1, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
            _ = try TimelineMerge.apply(syncBatch, at: .liveEnd, evidence: evidence, in: &txn)
            return try RedactionCascade(eraser: NoStoredPayloads()).settle(stored: [redaction.id], room: room, rules: rules, in: &txn)
        }

        // Act
        let settlement = try await SchemaFixture.write(fixture.writer) { txn throws(StoreFailure) in
            let outcome = try TimelineMerge.apply(contextBatch, at: .island(focus: target.id), evidence: .none, in: &txn)
            let settled = try RedactionCascade(eraser: NoStoredPayloads()).settle(stored: [target.id], room: room, rules: rules, in: &txn)
            return CascadeMerge(outcome: outcome, settlement: settled)
        }
        let stored = try await fixture.read { snapshot throws(StoreFailure) in
            try snapshot.query(StoredEventProbe.byID, target.id.rawValue).first
        }
        let audit = try await fixture.audit([room])

        // Assert
        guard case .applied(let report) = settlement.outcome else {
            Issue.record("expected the island merged, got \(settlement.outcome)")
            return
        }
        #expect(earlier.redacted == [])
        #expect(report.placedInIslands.count == 1)
        #expect(settlement.settlement.redacted == [target.id])
        #expect(stored == StoredEventRow(redaction: .redacted, redactedBy: redaction.id.rawValue, raw: expected))
        #expect(audit.mismatches == [])
    }

    /// Redacting the current `m.room.encryption` of an encrypted room through an `m.room.redaction` keeps the
    /// room encrypted with its settings and records the downgrade in the redaction's commit (C90, C62).
    @Test func redactingEncryptionEventKeepsRoomEncryptedWithDowngrade() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("encrypted")
        let encryption = try CascadeBatch.encryptionEvent(in: room)
        let delta = try RoomEvents.join(RoomEvents.after([encryption]), in: room)
        let facts = RoomFacts(account: RelationsFixture.alice)
        let ingest = RoomStateIngest(account: RelationsFixture.alice)
        try await SchemaFixture.write(fixture.writer) { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
        let before = try await fixture.read { snapshot throws(StoreFailure) in try facts.encryption(of: room, in: snapshot) }

        // Act
        try await fixture.store([.redaction("redact-encryption", of: "encryption")], in: room)
        let after = try await fixture.read { snapshot throws(StoreFailure) in try facts.encryption(of: room, in: snapshot) }
        let encryptionNid = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.lookup(EventID.make("encryption")) }
        let stored = try await fixture.read { snapshot throws(StoreFailure) in
            try snapshot.query(StoredEventProbe.byID, EventID.make("encryption").rawValue).first
        }

        // Assert
        guard case .interned(let reference) = encryptionNid else {
            Issue.record("expected the encryption event interned")
            return
        }
        let settings = EncryptionSettings(algorithm: .megolmV1, rotation: .specDefaults, event: reference.nid)
        #expect(before == .encrypted(settings, downgrade: .none))
        #expect(after == .encrypted(settings, downgrade: .encryptionStateMissingOrInvalid))
        #expect(stored?.redaction == .redacted)
        #expect(stored?.redactedBy == EventID.make("redact-encryption").rawValue)
    }

    /// An `m.room.encryption` that the state writer stores after its redaction was committed is redacted by
    /// `settle` in the same transaction, so the room is encrypted with the downgrade recorded at once.
    @Test func encryptionEventStoredAfterItsRedactionDowngradesInTheSameCommit() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("late-encryption")
        let rules = fixture.rules
        let encryption = try CascadeBatch.encryptionEvent(in: room)
        let delta = try RoomEvents.join(RoomEvents.after([encryption]), in: room)
        let ingest = RoomStateIngest(account: RelationsFixture.alice)
        let facts = RoomFacts(account: RelationsFixture.alice)
        try await fixture.store([.redaction("redact-encryption", of: "encryption")], in: room)

        // Act
        let settlement = try await SchemaFixture.write(fixture.writer) { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
            return try RedactionCascade(eraser: NoStoredPayloads()).settle(
                stored: [EventID.make("encryption")], room: room, rules: rules, in: &txn)
        }
        let after = try await fixture.read { snapshot throws(StoreFailure) in try facts.encryption(of: room, in: snapshot) }
        let encryptionNid = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.lookup(EventID.make("encryption")) }

        // Assert
        guard case .interned(let reference) = encryptionNid else {
            Issue.record("expected the encryption event interned")
            return
        }
        let settings = EncryptionSettings(algorithm: .megolmV1, rotation: .specDefaults, event: reference.nid)
        #expect(settlement.redacted == [EventID.make("encryption")])
        #expect(after == .encrypted(settings, downgrade: .encryptionStateMissingOrInvalid))
    }
}

/// What the act of the merge test returns from its transaction.
private struct CascadeMerge: Sendable {
    /// The merge of the target.
    let outcome: MergeOutcome
    /// The settlement after it.
    let settlement: RedactionSettlement
}

/// Batches of `TestEvent`s for `TimelineMerge.apply`, and the encryption event the state tests deliver.
private enum CascadeBatch {
    /// The edges of a first, unlimited sync of a room.
    static var syncEdges: SyncTimelineEdges {
        get throws {
            SyncTimelineEdges(limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20), since: nil, epoch: 1)
        }
    }

    /// `events` as a sync room timeline.
    static func sync(_ events: [TestEvent], room: RoomId) throws -> ServerOrderedBatch {
        try ServerOrderedBatch(room: room, events: try events.map(batchEvent), arrival: .liveSync, edges: .sync(try syncEdges))
    }

    /// `events` as a `/context` result without tokens.
    static func context(_ events: [TestEvent], room: RoomId) throws -> ServerOrderedBatch {
        try ServerOrderedBatch(
            room: room, events: try events.map(batchEvent), arrival: .context, edges: .context(ContextEdges(start: nil, end: nil)))
    }

    /// The room's `m.room.encryption` (state key `""`, Megolm, no rotation limits) as a sync decodes it.
    static func encryptionEvent(in room: RoomId) throws -> Decoded<TimelineEvent> {
        try RoomEvents.state(
            "m.room.encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, id: EventID.make("encryption").rawValue, in: room)
    }

    /// The batch columns of a test event, with its exact bytes.
    private static func batchEvent(_ event: TestEvent) throws -> BatchEvent {
        let category: EventCategory = event.stateKey.map { key in .state(StateKey(key)) } ?? .message
        return BatchEvent(
            id: event.id, sender: event.sender, type: try EventType(event.type), category: category,
            originTimestamp: ServerInstant(milliseconds: event.timestamp), decode: .valid, raw: event.raw)
    }
}

/// One stored event's redaction columns and bytes.
private struct StoredEventRow: Sendable, Equatable, SQLRowDecodable {
    /// `event.redaction`.
    let redaction: RedactionState
    /// The ID of `event.redacted_by`.
    let redactedBy: String?
    /// `event.raw`.
    let raw: [UInt8]

    /// A row from its values.
    init(redaction: RedactionState, redactedBy: String?, raw: [UInt8]) {
        self.redaction = redaction
        self.redactedBy = redactedBy
        self.raw = raw
    }

    /// Decodes `redaction, redacted_by's event ID, raw`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        self.init(redaction: try row.code(RedactionState.self, 0), redactedBy: try row.optionalText(1), raw: try row.blob(2))
    }
}

/// Reads one stored event by ID.
private enum StoredEventProbe: StoreQuery {
    /// By event ID.
    case byID

    /// The event ID.
    typealias Bindings = String
    /// The row.
    typealias Row = StoredEventRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT e.redaction, b.event_id, e.raw FROM event AS e JOIN event_ref AS t ON t.event_nid = e.event_nid
        LEFT JOIN event_ref AS b ON b.event_nid = e.redacted_by WHERE t.event_id = ?
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
