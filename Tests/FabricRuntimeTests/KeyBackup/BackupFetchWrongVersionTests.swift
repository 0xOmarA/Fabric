import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The on-demand backup fetch when the version it fetches from is no longer the current one (EI 1.27, C73; the audit's
/// C-12): the server's `M_WRONG_ROOM_KEYS_VERSION` makes the version be read again, its trust unknown until then, as the
/// full restore does. Before, it read as "the backup does not hold the session" and nothing read the version.
@Suite(.scratchDirectory)
struct BackupFetchWrongVersionTests {
    /// The fetch is answered `M_WRONG_ROOM_KEYS_VERSION`: its answer is the wrong version, and settling it asks for one
    /// version read and leaves the backup's trust unknown.
    @Test func aWrongVersionAnswerReadsTheVersionAgain() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make(backup: true)
        let backup = try await UnitBackup.make(on: unit)
        var kinds = unit.unit.kinds
        try kinds.register(ReadBackupVersionKind(device: unit.unit.own, sender: UnreachableServer()))
        let kind = BackupFetchKind(device: unit.unit.own, sender: WrongVersionServer(), decryption: unit.decryption, creator: IntentCreator(kinds: kinds))
        let session = try MegolmSessionIdText.of(try Megolm.newOutbound())
        let planned = BackupFetchPayload(session: session, room: unit.room, version: backup.version, stage: .planned)

        // Act
        let answer = try await kind.runRemote(.fetch, planned, trace: TraceID.random())
        let answered = BackupFetchPayload(session: session, room: unit.room, version: backup.version, stage: .answered(answer))
        _ = try await unit.write { txn throws(StoreFailure) in try kind.runLocal(.settle, answered, in: &txn) }
        let reads = try await unit.unit.intents(of: ReadBackupVersionKind.id)
        let trust = try await unit.read { snapshot throws(StoreFailure) in try BackupStateStore.current(in: snapshot).trust }

        // Assert
        #expect(answer == .wrongVersion)
        #expect(reads == 1)
        #expect(trust == .notApplicable)
    }

    /// The answer's JSON form: a wrong version round-trips, and is also marked absent, so a build before it reads the
    /// answer as the backup holding no copy; the absent answer of such a build reads as before.
    @Test func theWrongVersionAnswerReadsAsAbsentToAnOlderBuild() throws {
        // Arrange
        let session = try MegolmSessionIdText.of(try Megolm.newOutbound())
        let room = try RoomId("!room:fabric.test")
        let version = try BackupVersion("1")
        let wrong = BackupFetchPayload(session: session, room: room, version: version, stage: .answered(.wrongVersion))
        let olderForm: JSONValue = [
            "session": session.jsonValue(), "room": room.jsonValue(), "version": "1", "stage": "answered", "answer": ["absent": true],
        ]

        // Act
        let encoded = wrong.jsonValue()
        var answer: JSONValue?
        if case .object(let object) = encoded {
            answer = object["answer"]
        }
        let decoded = try BackupFetchPayload(json: try JSONDocument.parse(encoded.encoded()).root)
        let older = try BackupFetchPayload(json: try JSONDocument.parse(olderForm.encoded()).root)

        // Assert
        #expect(decoded.stage == .answered(.wrongVersion))
        #expect(answer == ["absent": true, "wrongVersion": true])
        #expect(older.stage == .answered(.notInBackup))
    }
}

/// A homeserver whose backup version moved on: every request is refused with `M_WRONG_ROOM_KEYS_VERSION`.
private struct WrongVersionServer: RequestSender {
    /// The version the server names as current.
    static let current = try! BackupVersionID("2")

    /// Refuses.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .rejected(.wrongRoomKeysVersion(current: Self.current), status: 403)
    }

    /// Refuses.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .rejected(.wrongRoomKeysVersion(current: Self.current), status: 403)
    }
}
