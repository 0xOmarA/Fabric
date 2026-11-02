import FabricAPI
import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricWork
import Synchronization
import Testing

/// `adoptIdentity` through the production composition (spec "Server-side key backups": a backup key from secret storage
/// that derives the version's public key makes the version trusted; EI 1.24, 1.27; the A49 repair R202): the operation
/// runs in the owner's intent engine of a production `ProcessRuntime`, its requests answered by a `MemoryHomeserver`
/// scripted as a spec-following server answers them.
@Suite(.scratchDirectory)
struct AdoptionRuntimeTests {
    /// A new login whose acquisition read found no backup; another device has created version 1 since, and secret storage
    /// holds the published master key's seed and version 1's key under the key `K` the user entered. `adoptIdentity`
    /// adopts the identity, and its own `GET /room_keys/version` decides the backup: version 1 is recorded as the one
    /// uploads go to (`keyMatchesTrustedKey`), its key is held from secret storage, the master key signs it, and the
    /// restore fetches the rooms' keys. The restore's fetch is awaited only once the store shows the restore started, so
    /// an adoption that started none fails the test instead of waiting for a fetch that never comes.
    @Test func recoveryKeyUnlockOnANewLoginAdoptsTheBackupItsOwnVersionReadFindsAndRestoresIt() async throws {
        // Arrange
        let launch = try await BackupLaunch.start()
        try await launch.declineCrossSigning()
        try await launch.seedRooms()
        let scene = try await AdoptionServer.script(launch)

        // Act
        let operation = try await launch.startOperation(PreparedIdentityOperation.adoptIdentity(scene.entered))
        let status = try await launch.ended(operation)
        let version = try BackupVersion("1")
        let restore = try await launch.launch.owner.readers.read { snapshot throws(StoreFailure) -> HeldAndRestored in
            var source: KeySource?
            if case .found(let key) = try PrivateKeyStore.key(.backupDecryption, in: snapshot) {
                source = key.source
            }
            return HeldAndRestored(held: source, restoreStarted: try RestoreProgressStore.isSeeded(version, in: snapshot))
        }.value
        if restore.restoreStarted {
            _ = await launch.server.awaitRequest(BackupLaunch.roomRestore)
        }
        let reading = try await launch.reading()
        let signatureWrites = launch.server.count(matching: AdoptionServer.signatureWrite)
        let restoreFetches = launch.server.count(matching: BackupLaunch.roomRestore)
        await launch.quit()

        // Assert
        #expect(scene.versionBeforeTheUnlock == .confirmedAbsent)
        #expect(status == .ended(.succeeded))
        #expect(reading.state.known?.version == version)
        #expect(reading.state.trust == .keyMatchesTrustedKey)
        #expect(restore == HeldAndRestored(held: .secretStorage, restoreStarted: true))
        #expect(signatureWrites == 1)
        #expect(restoreFetches >= 1)
    }
}

/// The held backup key's source and whether the restore of version 1 started.
private struct HeldAndRestored: Sendable, Equatable {
    /// Where the held key came from; nil when none is held.
    let held: KeySource?
    /// Whether the restore was started.
    let restoreStarted: Bool
}

/// The server of a new login about to unlock: its acquisition read answered that there is no backup, then version 1
/// appears, opened by a backup key that secret storage holds under `K` with the published master key's seed. The server
/// keeps the `auth_data` a `PUT` to version 1 sends, as a spec-following server does.
struct AdoptionServer {
    /// `PUT /room_keys/version/1`, the master key's signature on version 1.
    static let signatureWrite = RequestPattern(.put, "/_matrix/client/v3/room_keys/version/1")

    /// The key the user entered.
    let entered: UnlockedSecretStorageKey
    /// The backup version the store knew before the unlock.
    let versionBeforeTheUnlock: BackupVersionKnowledge

    /// Answers the launch's acquisition read with `M_NOT_FOUND`, waits until the owner recorded it, then scripts the
    /// secrets, the own keys, version 1, its signature write and the restore's fetches.
    static func script(_ launch: BackupLaunch) async throws -> AdoptionServer {
        let server = launch.server
        _ = await server.awaitRequest(BackupLaunch.versionRead)
        server.answer(BackupLaunch.versionRead, with: .matrixError(status: 404, errcode: "M_NOT_FOUND", message: "No current backup version"))
        let before = try await launch.follow { $0.state.version != .neverRead }.state.version
        let keyId = try SecretStorageKeyId("K")
        let key = SecretStorageKey.generate()
        let master = try PrivateKeyMaterial(RandomBytes.secret(count: 32))
        let masterPublic = try Ed25519PrivateKey(seed: master.secret).publicKey.base64
        let backupKey = try BackupPrivateKey.generate()
        let user = await launch.own.user.rawValue
        server.answerAlways(
            RequestPattern(.get, await launch.accountDataPath("m.cross_signing.master")),
            with: .response(.ok(try document(master, as: .crossSigningMaster, under: keyId, key: key))))
        for secret in ["m.cross_signing.self_signing", "m.cross_signing.user_signing"] {
            server.answerAlways(
                RequestPattern(.get, await launch.accountDataPath(secret)),
                with: .response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Account data not found")))
        }
        server.answerAlways(
            RequestPattern(.get, await launch.accountDataPath("m.megolm_backup.v1")),
            with: .response(.ok(try document(try PrivateKeyMaterial(backupKey.key.secret), as: .megolmBackupV1, under: keyId, key: key))))
        let ownKeys: JSONValue = [
            "master_keys": [JSONKey(user): ["user_id": .string(user), "usage": ["master"], "keys": [JSONKey("ed25519:\(masterPublic)"): .string(masterPublic)]]]
        ]
        server.answerAlways(RequestPattern(.post, "/_matrix/client/v3/keys/query"), with: .response(.ok(ownKeys)))
        let authData = Mutex(KeyBackupUnit.authData(of: backupKey))
        server.addRoute(
            MemoryRoute("current backup version", serving: BackupLaunch.versionRead) { _, _ in
                .answer(
                    .response(
                        .ok([
                            "algorithm": "m.megolm_backup.v1.curve25519-aes-sha2", "auth_data": authData.withLock { $0 }, "count": .number(JSONNumber(0)),
                            "etag": "1", "version": "1",
                        ])))
            })
        server.addRoute(
            MemoryRoute("backup version update", serving: Self.signatureWrite) { request, _ in
                guard case .bytes(let bytes) = request.body, let body = try? JSONDocument.parse(bytes).root.decode(JSONValue.self),
                    case .object(let fields) = body, let updated = fields["auth_data"]
                else {
                    return .answer(.response(.matrixError(status: 400, errcode: "M_BAD_JSON", message: "No auth_data")))
                }
                authData.withLock { $0 = updated }
                return .answer(.response(.ok([:])))
            })
        return AdoptionServer(entered: UnlockedSecretStorageKey(keyId: keyId, key: key), versionBeforeTheUnlock: before)
    }

    /// A secret-storage document holding `material` as `secret` under `keyId`.
    private static func document(_ material: PrivateKeyMaterial, as secret: SecretName, under keyId: SecretStorageKeyId, key: SecretStorageKey) throws
        -> JSONValue
    {
        let copy = try SecretStorageCrypto.encrypt(material, as: secret, under: keyId, key: key)
        return .object(
            JSONObject(members: [
                JSONObject.Member(key: "encrypted", value: .object(JSONObject(members: [JSONObject.Member(key: JSONKey(keyId.rawValue), value: .object(copy.encrypted))])))
            ]))
    }
}
