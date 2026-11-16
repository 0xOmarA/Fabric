import FabricAPI
import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// `adoptIdentity` decides the backup from the version it read with the secrets, never from a store that has not read
/// one (spec "Server-side key backups": a key from secret storage that derives the version's public key makes it trusted;
/// EI 1.27; the A49 repair R202): a new login that unlocks with its recovery key adopts the server's version, holds its key
/// and restores it in the unlock's own transaction. The production `OperationUnlock` decides over the reads a scripted
/// server answered, with W8.3's production `BackupJobs` recording the version.
@Suite(.scratchDirectory)
struct AdoptionBackupVersionTests {
    /// The server's version 7 is opened by the backup key secret storage holds under the entered key: the version is
    /// recorded as the one uploads go to (`keyMatchesTrustedKey`), the key is held from secret storage, and the restore of
    /// version 7 starts. A store that never read a version before the unlock gets all three.
    @Test func freshLoginUnlockAdoptsTheServersBackupAndRestoresIt() async throws {
        // Arrange
        let unlock = try await UnlockScene.make()
        let read = VersionRead.version(try unlock.serverVersion("7", openedBy: unlock.backupKey))

        // Act
        let outcome = try await unlock.decide(versionRead: read)

        // Assert
        #expect(outcome.advanced)
        #expect(outcome.state.known?.version == (try BackupVersion("7")))
        #expect(outcome.state.trust == .keyMatchesTrustedKey)
        #expect(outcome.heldBackupKey == .secretStorage)
        #expect(outcome.restoreSeeded)
    }

    /// The server's current version is opened by another key than the one in secret storage: the read is recorded, untrusted
    /// (no signature of a key this device trusts, no held key that opens it), and nothing is held or restored.
    @Test func unlockRecordsAVersionItsKeyDoesNotOpenAsUntrusted() async throws {
        // Arrange
        let unlock = try await UnlockScene.make()
        let read = VersionRead.version(try unlock.serverVersion("8", openedBy: try BackupPrivateKey.generate()))

        // Act
        let outcome = try await unlock.decide(versionRead: read)

        // Assert
        #expect(outcome.advanced)
        #expect(outcome.state.known?.version == (try BackupVersion("8")))
        #expect(outcome.state.trust == .untrusted)
        #expect(outcome.heldBackupKey == nil)
        #expect(!outcome.restoreSeeded)
    }

    /// The server has no backup: the unlock records that, so no upload or restore waits for a version read.
    @Test func unlockRecordsAServerWithoutBackup() async throws {
        // Arrange
        let unlock = try await UnlockScene.make()

        // Act
        let outcome = try await unlock.decide(versionRead: VersionRead.none)

        // Assert
        #expect(outcome.advanced)
        #expect(outcome.state.version == .confirmedAbsent)
        #expect(outcome.heldBackupKey == nil)
    }
}

/// A new device about to adopt its account's identity: the store has never read a backup version; secret storage (as the
/// unlock's reads return it) holds the master key's seed and a backup key under the entered key `K`; the own keys publish
/// that master key.
struct UnlockScene {
    /// The store.
    let unit: KeyBackupUnit
    /// The operation's payload at its unlock check.
    let payload: IdentityOperationPayload
    /// The secret documents the unlock read, in `SecretName.held` order.
    let documents: [CheckResult]
    /// The own keys the unlock read.
    let ownKeys: DeviceKeysQueryResult
    /// The backup key in secret storage.
    let backupKey: BackupPrivateKey

    /// A scene with a fresh store and fresh keys.
    static func make() async throws -> UnlockScene {
        let unit = try await KeyBackupUnit.make()
        let keyId = try SecretStorageKeyId("K")
        let key = SecretStorageKey.generate()
        let master = try PrivateKeyMaterial(RandomBytes.secret(count: 32))
        let masterPublic = try Ed25519PrivateKey(seed: master.secret).publicKey.base64
        let backupKey = try BackupPrivateKey.generate()
        let backupMaterial = try PrivateKeyMaterial(backupKey.key.secret)
        let id = IntentID.random()
        let prepared = PreparedIdentityOperation.adoptIdentity(UnlockedSecretStorageKey(keyId: keyId, key: key))
        try await unit.write { txn throws(StoreFailure) in
            try IdentityJournal.insert(id, kind: .adoptIdentity, material: prepared.material, in: &txn)
        }
        var payload = IdentityOperationPayload(operation: id, kind: .adoptIdentity)
        payload.facts.target = keyId
        let documents: [CheckResult] = try SecretName.held.map { secret in
            switch secret {
            case .crossSigningMaster: .document(.present(try document(master, as: secret, under: keyId, key: key)))
            case .megolmBackupV1: .document(.present(try document(backupMaterial, as: secret, under: keyId, key: key)))
            default: .document(.absent)
            }
        }
        let user = unit.own.user.rawValue
        let keysJSON =
            #"{"master_keys":{"\#(user)":{"user_id":"\#(user)","usage":["master"],"keys":{"ed25519:\#(masterPublic)":"\#(masterPublic)"}}}}"#
        let ownKeys = try DeviceKeysQueryResult(json: try JSONDocument.parse(Array(keysJSON.utf8)).root)
        return UnlockScene(unit: unit, payload: payload, documents: documents, ownKeys: ownKeys, backupKey: backupKey)
    }

    /// The version `name` as `GET /room_keys/version` answers it, its `auth_data` naming `key`'s public half.
    func serverVersion(_ name: String, openedBy key: BackupPrivateKey) throws -> ServerBackupVersion {
        guard case .object(let authData) = KeyBackupUnit.authData(of: key) else {
            throw UnlockSceneError.authData
        }
        return ServerBackupVersion(
            version: try BackupVersionID(name), algorithm: BackupTrustEvaluation.algorithm, authData: authData, count: 0)
    }

    /// Runs the production unlock decision over the documents, `versionRead` and the own keys, then reads what it left.
    func decide(versionRead: VersionRead) async throws -> UnlockOutcome {
        let context = IdentityOperationContext(
            device: unit.own, sender: UnreachableServer(), editing: UnusedSecretEditing(), backupJobs: BackupJobs(),
            progress: UnusedBackupProgress(), creator: IntentCreator(kinds: unit.kinds))
        let results = documents + [.version(versionRead)]
        let payload = payload
        let ownKeys = ownKeys
        return try await unit.write { txn throws(StoreFailure) in
            let step = try OperationUnlock(context: context).decide(results, keys: ownKeys, payload, in: &txn)
            let advanced: Bool =
                switch step {
                case .next: true
                default: false
                }
            let state = try BackupStateStore.current(in: txn)
            var source: KeySource?
            if case .found(let held) = try PrivateKeyStore.key(.backupDecryption, in: txn) {
                source = held.source
            }
            let seeded = try state.known.map { known throws(StoreFailure) in try RestoreProgressStore.isSeeded(known.version, in: txn) } ?? false
            return UnlockOutcome(advanced: advanced, state: state, heldBackupKey: source, restoreSeeded: seeded)
        }
    }

    /// A secret document holding `material` under `keyId`.
    private static func document(_ material: PrivateKeyMaterial, as secret: SecretName, under keyId: SecretStorageKeyId, key: SecretStorageKey) throws
        -> JSONObject
    {
        let copy = try SecretStorageCrypto.encrypt(material, as: secret, under: keyId, key: key)
        return JSONObject(members: [
            JSONObject.Member(key: "encrypted", value: .object(JSONObject(members: [JSONObject.Member(key: JSONKey(keyId.rawValue), value: .object(copy.encrypted))])))
        ])
    }
}

/// What one unlock decision left.
struct UnlockOutcome: Sendable {
    /// Whether the operation moved on to its next phase.
    let advanced: Bool
    /// The backup state.
    let state: BackupState
    /// The held backup key's source.
    let heldBackupKey: KeySource?
    /// Whether the restore of the known version started.
    let restoreSeeded: Bool
}

/// Why a scene could not be built.
enum UnlockSceneError: Error {
    /// The auth data is not an object.
    case authData
}

/// Secret-storage editing the unlock decision never calls.
struct UnusedSecretEditing: SecretStorageEditing {
    /// Never fetched.
    func fetchLatest(_ document: SecretStorageDocument, trace: TraceID) async throws(RemoteFailure) -> DocumentCopy {
        throw .classified(.localFault)
    }

    /// Never merged.
    func merge(_ patch: SecretStoragePatch, onto latest: DocumentCopy) -> PatchMerge {
        .preconditionFailed
    }

    /// Never put.
    func put(_ write: DocumentWrite, to document: SecretStorageDocument, trace: TraceID) async throws(RemoteFailure) {
        throw .classified(.localFault)
    }

    /// Never applied.
    func isApplied(_ patch: SecretStoragePatch, in latest: DocumentCopy) -> Bool {
        false
    }
}

/// Backup progress the unlock decision never waits on.
struct UnusedBackupProgress: BackupProgressWaiting {
    /// Returns at once, waiting on nothing: the step reads the rows itself.
    func awaitRestore(of version: BackupVersionID) async -> RestoreWaitEnd { .interrupted }
    /// Returns at once, waiting on nothing: the step reads the rows itself.
    func awaitUploadDrain(to version: BackupVersionID, own: OwnDevice) async -> UploadWaitEnd { .interrupted }
    /// Returns at once.
    func awaitSyncedBackupKeyChange(within bound: Duration) async {}
    /// Returns at once.
    func awaitDeviceKeyUpload() async {}
    /// Returns at once.
    func pause(for duration: Duration) async {}
}
