import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The `key_backup.yaml` operations that production does not send, through their typed endpoints and Fabric's
/// request coordinator, against tuwunel (ES 4.1 "every served operation is exercised"; EI 3.1). The restore, fetch,
/// upload and version operations are exercised by the backup jobs' own integration tests.
@Suite(.scratchDirectory)
struct KeyBackupEndpointIntegrationTests {
    /// On a version Fabric posted with `PostRoomKeysVersion`, one session is stored with `PutRoomKeyBySessionId`
    /// and then a second one in the same room, and a room of two with `PutRoomKeysByRoomId`; each answer counts the
    /// keys and carries a new `etag`. `GetRoomKeys` reads the four back with the indices, flags and encrypted data
    /// sent, and `GetRoomKeysVersion` describes the version with the algorithm and public key it was created with,
    /// the count of four and the `etag` of the last write. `DeleteRoomKeyBySessionId` then removes one session,
    /// `DeleteRoomKeysByRoomId` the room of two and `DeleteRoomKeys` the rest: after each, both the answer's count
    /// and the key set `GetRoomKeys` reads shrink by exactly what was deleted, and a raw read of the current
    /// version, which bypasses FabricAPI's decoding, ends with the version and no keys. Level L1 (tuwunel).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func keyBackupBehavesAgainstTuwunel() async throws {
        try await BackupScenario.with { scenario in
            // Arrange
            let client = TypedBackupClient(scenario: scenario)
            let key = try BackupPrivateKey.generate()
            let single = try RoomId("!single:example.org")
            let whole = try RoomId("!whole:example.org")
            let first = try BackupEntry.make(room: single, for: key, firstIndex: 0, forwarded: 0, verified: true)
            let second = try BackupEntry.make(room: single, for: key, firstIndex: 7, forwarded: 1, verified: false)
            let third = try BackupEntry.make(room: whole, for: key, firstIndex: 2, forwarded: 0, verified: false)
            let fourth = try BackupEntry.make(room: whole, for: key, firstIndex: 0, forwarded: 3, verified: true)
            let authData = JSONObject(members: [JSONObject.Member(key: "public_key", value: .string(key.publicKey.base64))])
            let version = try await client.send(
                PostRoomKeysVersion(request: PostRoomKeysVersionRequest(algorithm: .mMegolmBackupV1Curve25519AesSha2, authData: authData))
            ).version
            let wholeRoom = RoomKeyBackup(sessions: JSONMap([JSONKey(third.session): third.data, JSONKey(fourth.session): fourth.data]))

            // Act
            let putFirst = try await client.send(PutRoomKeyBySessionId(roomId: single, sessionId: first.session, version: version, request: first.data))
            let putSecond = try await client.send(
                PutRoomKeyBySessionId(roomId: single, sessionId: second.session, version: version, request: second.data))
            let putRoom = try await client.send(PutRoomKeysByRoomId(roomId: whole, version: version, request: wholeRoom))
            let stored = try await client.send(GetRoomKeys(version: version))
            let described = try await client.send(GetRoomKeysVersion(version: version))
            let deletedSession = try await client.send(DeleteRoomKeyBySessionId(roomId: single, sessionId: first.session, version: version))
            let afterSession = try await client.send(GetRoomKeys(version: version))
            let deletedRoom = try await client.send(DeleteRoomKeysByRoomId(roomId: whole, version: version))
            let afterRoom = try await client.send(GetRoomKeys(version: version))
            let deletedAll = try await client.send(DeleteRoomKeys(version: version))
            let afterAll = try await client.send(GetRoomKeys(version: version))
            let server = try await scenario.serverVersion(of: scenario.alice)

            // Assert
            #expect([putFirst.count, putSecond.count, putRoom.count] == [1, 2, 4])
            #expect(Set([putFirst.etag, putSecond.etag, putRoom.etag]).count == 3)
            #expect(BackedUpKey.all(in: stored) == Set([first, second, third, fourth].map(\.key)))
            #expect(try [first, second, third, fourth].allSatisfy { try $0.matches(stored) })
            #expect(described.version == version)
            #expect(described.algorithm == .mMegolmBackupV1Curve25519AesSha2)
            #expect(described.authData[JSONKey("public_key")] == .string(key.publicKey.base64))
            #expect(described.count == 4)
            #expect(described.etag == putRoom.etag)
            #expect(deletedSession.count == 3)
            #expect(BackedUpKey.all(in: afterSession) == Set([second, third, fourth].map(\.key)))
            #expect(deletedRoom.count == 1)
            #expect(BackedUpKey.all(in: afterRoom) == [second.key])
            #expect(deletedAll.count == 0)
            #expect(BackedUpKey.all(in: afterAll).isEmpty)
            #expect(server == ServerBackup(version: version.rawValue, count: 0))
        }
    }
}

/// Sends typed endpoints as the scenario's Fabric device, through its request sender and coordinator.
private struct TypedBackupClient {
    /// The scenario.
    let scenario: BackupScenario

    /// Sends `endpoint` and returns its decoded answer.
    func send<E: Endpoint>(_ endpoint: E) async throws -> E.Response {
        try await scenario.sender.send(endpoint, scope: scenario.device.own.scope, options: SendOptions(trace: TraceID.random())).value
    }
}

/// One backed-up key as the server lists it.
private struct BackedUpKey: Hashable {
    /// Its room.
    let room: String
    /// Its session.
    let session: String

    /// Every key `response` lists; a room listed without sessions adds none.
    static func all(in response: GetRoomKeysResponse) -> Set<BackedUpKey> {
        Set(response.rooms.entries.flatMap { room, value in value.sessions.entries.keys.map { BackedUpKey(room: room.rawValue, session: $0.rawValue) } })
    }
}

/// One session's backup entry as Fabric sends it: a new Megolm session's key, encrypted for the backup key by
/// `BackupCipher`, with the given index and flags.
private struct BackupEntry {
    /// The room.
    let room: RoomId
    /// The session ID.
    let session: String
    /// The entry.
    let data: KeyBackupData
    /// The encrypted session as sent.
    let encrypted: BackedUpSessionData

    /// The key the server lists it under.
    var key: BackedUpKey { BackedUpKey(room: room.rawValue, session: session) }

    /// An entry of `room` for a new session, encrypted for `key`.
    static func make(room: RoomId, for key: BackupPrivateKey, firstIndex: Int64, forwarded: Int64, verified: Bool) throws -> BackupEntry {
        let state = Megolm.inbound(fromOutbound: try Megolm.newOutbound())
        let exported = try Megolm.export(state, at: state.firstKnownIndex)
        let plaintext: JSONValue = [
            "algorithm": "m.megolm.v1.aes-sha2", "sender_key": "", "sender_claimed_keys": [:],
            "session_key": .string(exported.base64.withSecretBytes { String(decoding: $0, as: UTF8.self) }), "forwarding_curve25519_key_chain": [],
        ]
        let ciphertext = try BackupCipher.encrypt(SecretBytes(plaintext.encoded()), for: key.publicKey)
        let encrypted = BackedUpSessionData(ciphertext: ciphertext.ciphertextBase64, ephemeral: ciphertext.ephemeralBase64, mac: ciphertext.macBase64)
        guard case .object(let sessionData) = encrypted.jsonValue() else {
            throw BackupEntryFailure.notAnObject
        }
        return BackupEntry(
            room: room, session: state.sessionId.value,
            data: KeyBackupData(firstMessageIndex: firstIndex, forwardedCount: forwarded, isVerified: verified, sessionData: sessionData),
            encrypted: encrypted)
    }

    /// Whether `response` lists this entry with the index, flags and encrypted session sent, whatever the order of
    /// the members the server wrote.
    func matches(_ response: GetRoomKeysResponse) throws -> Bool {
        guard let listed = response.rooms.entries[JSONKey(room.rawValue)]?.sessions.entries[JSONKey(session)] else {
            return false
        }
        let returned = try BackedUpSessionData(json: try JSONDocument.parse(JSONValue.object(listed.sessionData).encoded()).root)
        return listed.firstMessageIndex == data.firstMessageIndex && listed.forwardedCount == data.forwardedCount
            && listed.isVerified == data.isVerified && returned == encrypted
    }
}

/// Why an entry could not be built.
private enum BackupEntryFailure: Error {
    /// The encrypted session did not encode as an object.
    case notAnObject
}
