import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// A reaction, an edit or a reference that is removed keeps its relation row, holding only that it was a relation and its
/// type (stored as `unknown` with `raw_rel_type` as sent, no key, validity `redacted`), not the message it named (its
/// target is the removal itself) nor a time (`order_ts` 0): the redaction strips the
/// relation from the stored bytes, and without the row the timeline drew the removed event as a deleted message (owner
/// report R19 of 2026-11-17). What the relation was is primary data (`redacted_relation`, written when the redaction is
/// applied), so the row comes back from it in a rebuild, a repair's chunked rebuild and a rebuild from nothing after
/// every relation output was deleted; the incremental index equals the rebuild; a removed thread reply and a removed
/// message keep no row (they were messages, and show as removed).
@Suite(.scratchDirectory)
struct RemovedRelationRowTests {
    /// The room.
    static let room = RoomID.make("removed")

    /// After the removal the row holds the type only, pointing at the removal, and a rebuild, a repair and a rebuild from
    /// nothing write the same row.
    @Test(arguments: RemovedRelationCase.all)
    func removedRelationKeepsItsTypeAndTargetOnly(_ removed: RemovedRelationCase) async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        try await fixture.store([.message("message", "hello"), removed.event], in: Self.room)
        try await fixture.store([.redaction("removal", of: "relating", timestamp: 3_000)], in: Self.room)

        // Act
        let kept = try await Self.row(fixture)
        try await Self.rebuild(fixture)
        let rebuilt = try await Self.row(fixture)
        _ = try await ChunkedRebuilds.run(RelationsIndex(ownUser: RelationsFixture.alice, plaintext: fixture.plaintexts), room: Self.room, writer: fixture.writer)
        let repaired = try await Self.row(fixture)
        try await ChunkedRebuilds.wipeRelations(fixture.writer)
        _ = try await ChunkedRebuilds.run(RelationsIndex(ownUser: RelationsFixture.alice, plaintext: fixture.plaintexts), room: Self.room, writer: fixture.writer)
        let fromNothing = try await Self.row(fixture)
        let audit = try await fixture.audit([Self.room])

        // Assert
        #expect(kept == removed.kept)
        #expect(rebuilt == removed.kept)
        #expect(repaired == removed.kept, "a repair's chunked rebuild lost the row")
        #expect(fromNothing == removed.kept, "a rebuild from nothing lost the row")
        #expect(audit.mismatches.isEmpty, "\(audit.mismatches)")
    }

    /// The relation row of the relating event, as stored.
    static func row(_ fixture: RelationsFixture) async throws -> KeptRelationRow? {
        try await fixture.read { snapshot throws(StoreFailure) in
            try snapshot.query(KeptRelationProbe.ofRelating, EventID.make("relating").rawValue).first
        }
    }

    /// Rebuilds the room's relations in one commit.
    static func rebuild(_ fixture: RelationsFixture) async throws {
        let index = RelationsIndex(ownUser: RelationsFixture.alice, plaintext: fixture.plaintexts)
        _ = try await fixture.writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            try index.rebuild(.room(room), in: &txn)
        }
    }
}

/// One removed relating event, with the row it keeps.
struct RemovedRelationCase: Sendable, CustomTestStringConvertible {
    /// The event, named `relating`, sent by Bob.
    let event: TestEvent
    /// The row kept after its removal, nil for none.
    let kept: KeptRelationRow?
    /// The case's name.
    let testDescription: String

    /// A reaction, an encrypted reaction, an edit, a poll vote (a reference), a thread reply and a plain message.
    static let all = [
        RemovedRelationCase(
            event: .reaction("relating", to: "message", key: "flamingo-ok", sender: RelationsFixture.bob, timestamp: 2_000),
            kept: KeptRelationRow(type: 5, rawType: "m.annotation", key: nil, normalizedKey: nil, validity: 3, target: EventID.make("removal").rawValue, time: 0),
            testDescription: "reaction"),
        RemovedRelationCase(
            event: TestEvent(
                "relating", type: "m.room.encrypted", timestamp: 2_000,
                content: [
                    "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AAAA", "session_id": "s1", "sender_key": "k", "device_id": "D",
                    "m.relates_to": ["rel_type": "m.annotation", "event_id": .string(EventID.make("message").rawValue), "key": "flamingo-ok"],
                ]),
            kept: KeptRelationRow(type: 5, rawType: "m.annotation", key: nil, normalizedKey: nil, validity: 3, target: EventID.make("removal").rawValue, time: 0),
            testDescription: "encrypted reaction"),
        RemovedRelationCase(
            event: .edit("relating", of: "message", "hello again", timestamp: 2_000),
            kept: KeptRelationRow(type: 5, rawType: "m.replace", key: nil, normalizedKey: nil, validity: 3, target: EventID.make("removal").rawValue, time: 0),
            testDescription: "edit"),
        RemovedRelationCase(
            event: TestEvent(
                "relating", type: "org.matrix.msc3381.poll.response", timestamp: 2_000,
                content: [
                    "m.relates_to": ["rel_type": "m.reference", "event_id": .string(EventID.make("message").rawValue)],
                    "org.matrix.msc3381.poll.response": ["answers": ["wed"]],
                ]),
            kept: KeptRelationRow(type: 5, rawType: "m.reference", key: nil, normalizedKey: nil, validity: 3, target: EventID.make("removal").rawValue, time: 0),
            testDescription: "poll vote"),
        RemovedRelationCase(event: .threadReply("relating", root: "message", "in the thread", timestamp: 2_000), kept: nil, testDescription: "thread reply"),
        RemovedRelationCase(event: .message("relating", "a message", timestamp: 2_000), kept: nil, testDescription: "message"),
    ]
}

/// The columns of a relation row a removal may keep.
struct KeptRelationRow: Sendable, Equatable, SQLRowDecodable {
    /// `rel_type`.
    let type: Int64
    /// `raw_rel_type`.
    let rawType: String
    /// `key`.
    let key: String?
    /// `key_norm`.
    let normalizedKey: String?
    /// `validity`.
    let validity: Int64
    /// The target's event ID.
    let target: String
    /// `order_ts`.
    let time: Int64

    /// A row from its values.
    init(type: Int64, rawType: String, key: String?, normalizedKey: String?, validity: Int64, target: String, time: Int64) {
        self.type = type
        self.rawType = rawType
        self.key = key
        self.normalizedKey = normalizedKey
        self.validity = validity
        self.target = target
        self.time = time
    }

    /// Decodes `rel_type, raw_rel_type, key, key_norm, validity, target's event ID, order_ts`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        self.init(
            type: try row.int64(0), rawType: try row.text(1), key: try row.optionalText(2), normalizedKey: try row.optionalText(3),
            validity: try row.int64(4), target: try row.text(5), time: try row.int64(6))
    }
}

/// Reads the relation row of an event by ID.
private enum KeptRelationProbe: StoreQuery {
    /// By the relating event's ID.
    case ofRelating

    /// The event ID.
    typealias Bindings = String
    /// The row.
    typealias Row = KeptRelationRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.rel_type, r.raw_rel_type, r.key, r.key_norm, r.validity, t.event_id, r.order_ts FROM event_relation AS r
        JOIN event_ref AS f ON f.event_nid = r.relating_nid JOIN event_ref AS t ON t.event_nid = r.target_nid WHERE f.event_id = ?
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
