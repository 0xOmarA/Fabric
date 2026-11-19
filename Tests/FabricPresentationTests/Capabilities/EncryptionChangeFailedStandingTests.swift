import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Testing

@testable import FabricPresentation

/// The conversation's standing when this account's change turning encryption on failed at the server (DC 9.4): the bar
/// takes the composer's place, so nothing is written into a held room until the person tries again or keeps it
/// unencrypted; once the change is no longer failed, the composer comes back.
@MainActor
@Suite(.scratchDirectory)
struct EncryptionChangeFailedStandingTests {
    /// A joined room whose change failed reads `encryptionChangeFailed`; with the failed change gone it reads joined. The
    /// test waits for the second reading only when the first named the failed change, so a reading that never names it
    /// fails instead of waiting.
    @Test func aFailedChangeTakesTheComposersPlaceUntilItIsGone() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!held:example.org")
        try await store.join(room, name: "Held")
        let change = try await Self.failedChange(in: room, store: store)
        let frames = TestFrames()
        let capabilities = LiveCapabilities(.member)
        let model = RoomStandingModel(
            room: room, own: PresentationStore.me, capabilities: capabilities, reader: store.readers, feed: store.feed, scheduler: frames)
        await frames.run { model.standing != .notRead }
        let failed = model.standing

        // Act
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(FailedIntentFixture.delete, Parameters("", change.bytes), effect: .changes([.outgoing: [.room(room)]]))
        }
        if failed == .encryptionChangeFailed {
            await frames.run { model.standing != failed }
        }
        let after = model.standing
        await store.release()

        // Assert
        #expect(failed == .encryptionChangeFailed)
        #expect(after == .joined)
    }

    /// Records Turn On for `room` as the import does (the room expected encrypted, the change on the room's lane) and
    /// marks the change failed, as the server's refusal leaves it.
    static func failedChange(in room: RoomId, store: PresentationStore) async throws -> IntentID {
        let time = ManualTimeSource()
        var kinds = IntentKindRegistry()
        try kinds.register(SetStateKind(device: PresentationStore.own, sender: MemoryHomeserverSender(server: MemoryHomeserver(time: time), time: time.timeSource)))
        let creator = IntentCreator(kinds: kinds)
        let command = SetStateCommand(
            room: room, eventType: try EventType("m.room.encryption"), stateKey: StateKey(""),
            content: JSONObject(members: [JSONObject.Member(key: "algorithm", value: "m.megolm.v1.aes-sha2")]))
        let id = IntentID.random()
        let refusal = String(decoding: TerminalReason.rejected(try ErrorCode("M_FORBIDDEN")).jsonValue().encoded(), as: UTF8.self)
        try await store.write { txn throws(StoreFailure) in
            _ = try creator.insert(
                NewIntent<SetStateKind>(
                    id: id, payload: SetStatePayload(command: command, sent: .notYet), key: IdempotencyKey(kind: SetStateKind.id, natural: id.bytes),
                    source: .internalWork, dependencies: [], trace: TraceID.random()),
                in: &txn)
            try ExpectedEncryption.expect(room, nid: try txn.intern(room), source: .turnedOnHere, invitees: [], in: &txn)
            try txn.execute(FailedIntentFixture.fail, Parameters(refusal, id.bytes), effect: .changes([.outgoing: [.room(room)]]))
        }
        return id
    }
}

/// The fixture's writes of an intent row: failed as a refusal leaves it, and gone.
private enum FailedIntentFixture: StoreStatement {
    /// Marks the intent failed.
    case fail
    /// Deletes it.
    case delete

    /// The terminal reason's text and the intent, or the intent.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .fail: "UPDATE intent SET state = 5, terminal_reason = ?1 WHERE intent_id = ?2"
        case .delete: "DELETE FROM intent WHERE intent_id = ?2 AND ?1 IS NOT NULL"
        }
    }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
