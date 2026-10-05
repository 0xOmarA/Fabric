import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// What a room's stored state still means after its bytes change underneath it: a redaction of the settings
/// event keeps the rotation limits the room became encrypted with (DC 9.4), and stored bytes that no longer
/// parse fail as `corruptRow` instead of reading as an absent key (DC 2.2).
///
/// The expected rotation is the one the received `m.room.encryption` states; the expected failures are the
/// store's typed corruption at `event.raw`, read back through the real readers and writers.
@Suite(.scratchDirectory)
struct StoredStateIntegrityTests {
    /// Redacting an `m.room.encryption` that declared `rotation_period_msgs: 50` through `RedactionCascade`
    /// keeps the declared limit and only records the downgrade, so a redaction cannot weaken Megolm rotation.
    @Test func redactedEncryptionEventKeepsDeclaredRotationAndRecordsDowngrade() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("rotation")
        let encryption = try RoomEvents.state(
            "m.room.encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2","rotation_period_msgs":50}"#,
            id: EventID.make("encryption").rawValue, in: room)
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

        // Assert
        guard case .interned(let reference) = encryptionNid else {
            Issue.record("expected the encryption event interned")
            return
        }
        let settings = EncryptionSettings(
            algorithm: .megolmV1, rotation: MegolmRotation(period: .specDefault, messages: .declared(50)), event: reference.nid)
        #expect(before == .encrypted(settings, downgrade: .none))
        #expect(after == .encrypted(settings, downgrade: .encryptionStateMissingOrInvalid))
    }

    /// A stored `m.room.history_visibility` whose bytes no longer parse makes the fact read fail with
    /// `corruptRow` at `event.raw`, instead of falling back to the `shared` default.
    @Test func unparseableStoredStateEventFailsFactReadAsCorruptRow() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        let facts = harness.facts
        let room = RoomEvents.room
        let intact = try await harness.read { txn throws(StoreFailure) in try facts.historyVisibility(of: room, in: txn) }
        try await harness.write { txn throws(StoreFailure) in
            try txn.execute(StoredRawCorruption.byEventID, "$visibility", effect: .changes([.roomState: [.room(room)]]))
        }

        // Act
        let failure = try await harness.read { txn throws(StoreFailure) -> StoreFailure? in
            do throws(StoreFailure) {
                _ = try facts.historyVisibility(of: room, in: txn)
                return nil
            } catch {
                return error
            }
        }

        // Assert
        #expect(intact == .known(.shared))
        #expect(failure == .corruptRow(RowLocation(module: .sync, column: "event.raw", defect: .undecodableJSON)))
    }

    /// A stored `m.room.create` whose bytes no longer parse makes the next state delta fail with `corruptRow`
    /// while resolving the room's validation rules, instead of validating with version 1's fallback.
    @Test func unparseableStoredCreateEventFailsStateApplicationAsCorruptRow() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        let room = RoomEvents.room
        let ingest = harness.ingest
        let delta = try RoomEvents.join(
            RoomEvents.after([try RoomEvents.state("m.room.power_levels", "", #"{"users":{"@alice:example.org":50}}"#, id: "$power2")]))
        try await harness.write { txn throws(StoreFailure) in
            try txn.execute(StoredRawCorruption.byEventID, "$create", effect: .changes([.roomState: [.room(room)]]))
        }

        // Act
        let failure = try await harness.write { txn throws(StoreFailure) -> StoreFailure? in
            do throws(StoreFailure) {
                _ = try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
                return nil
            } catch {
                return error
            }
        }

        // Assert
        #expect(failure == .corruptRow(RowLocation(module: .sync, column: "event.raw", defect: .undecodableJSON)))
    }
}

/// Overwrites one stored event's bytes with text that is not JSON, as store damage would.
private enum StoredRawCorruption: StoreStatement {
    /// By event ID.
    case byEventID

    /// The event ID.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString {
        "UPDATE event SET raw = CAST('{{not json' AS BLOB) WHERE event_nid = (SELECT event_nid FROM event_ref WHERE event_id = ?)"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
