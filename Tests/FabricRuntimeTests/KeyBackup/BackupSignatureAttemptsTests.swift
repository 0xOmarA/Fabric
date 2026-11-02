import FabricAPI
import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// The master key's trust signature on a backup version (EI 1.27 trust by key match) is written a bounded number of
/// times: a server that answers every `PUT /room_keys/version/{v}` but never keeps the signature must not keep an
/// identity operation on the account-security lane forever, writing again after every read-back that misses it.
@Suite(.scratchDirectory)
struct BackupSignatureAttemptsTests {
    /// `adoptIdentity` signs version 1 with the adopted master key; every read-back shows the version without the
    /// signature. The operation writes the signature `OperationRecording.missLimit` times, once per read-back that missed
    /// the previous write, then moves on to its last phase.
    @Test func aSignatureTheServerNeverKeepsIsWrittenAtMostTheMissLimitThenTheOperationMovesOn() async throws {
        // Arrange
        let scene = try await SigningScene.make()

        // Act
        let run = try await scene.runAgainstAServerThatDropsTheSignature(rounds: 12)

        // Assert
        #expect(run.writes == Int(OperationRecording.missLimit))
        #expect(run.position == .main(scene.finishIndex))
    }

    /// A signature write persisted with its attempts comes back with them after a restart, and one persisted by a build
    /// before the write counted them (`["signingWrite", version]`) decodes as the first attempt.
    @Test func aPersistedSignatureWriteKeepsItsAttemptsAndAnOlderOneDecodesAsTheFirst() throws {
        // Arrange
        let version = ServerBackupVersion(version: try BackupVersionID("1"), algorithm: BackupTrustEvaluation.algorithm, authData: JSONObject(), count: 0)
        let current = BackupStep.signingWrite(version, attempts: 2)
        let older: JSONValue = [.string("signingWrite"), version.jsonValue()]

        // Act
        let restored = try BackupStep(json: try JSONDocument.parse(current.jsonValue().encoded()).root)
        let upgraded = try BackupStep(json: try JSONDocument.parse(older.encoded()).root)

        // Assert
        #expect(restored == current)
        #expect(upgraded == .signingWrite(version, attempts: 0))
    }
}

/// An `adoptIdentity` at its backup signature phase, holding the master key and the key that opens version 1.
private struct SigningScene {
    /// The store.
    let unit: KeyBackupUnit
    /// The operation's payload at the start of the signature.
    let start: IdentityOperationPayload
    /// Version 1 as the server answers it, never signed.
    let unsigned: ServerBackupVersion
    /// The program index of the operation's last phase.
    let finishIndex: Int

    /// A fresh store whose journal holds the operation, holding a master key and version 1's backup key.
    static func make() async throws -> SigningScene {
        let unit = try await KeyBackupUnit.make()
        let backupKey = try BackupPrivateKey.generate()
        let master = try PrivateKeyMaterial(RandomBytes.secret(count: 32))
        let masterPublic = try Ed25519PrivateKey(seed: master.secret).publicKey.bytes
        let id = IntentID.random()
        let prepared = PreparedIdentityOperation.adoptIdentity(UnlockedSecretStorageKey(keyId: try SecretStorageKeyId("K"), key: SecretStorageKey.generate()))
        try await unit.write { txn throws(StoreFailure) in
            try IdentityJournal.insert(id, kind: .adoptIdentity, material: prepared.material, in: &txn)
            try PrivateKeyStore.store(master, as: .master, publicKey: masterPublic, source: .secretStorage, in: &txn)
        }
        try await unit.hold(backupKey, source: .secretStorage)
        let program = OperationProgram.steps(for: .adoptIdentity)
        let signIndex = try #require(program.firstIndex { $0.phase == .signBackup })
        let finishIndex = try #require(program.firstIndex { $0.phase == .finish })
        let version = try BackupVersionID("1")
        var payload = IdentityOperationPayload(operation: id, kind: .adoptIdentity).entering(.main(signIndex))
        payload.facts.backup.signTarget = version
        guard case .object(let authData) = KeyBackupUnit.authData(of: backupKey) else {
            throw UnlockSceneError.authData
        }
        return SigningScene(
            unit: unit, start: payload.at(.backup(.signingRead(0))),
            unsigned: ServerBackupVersion(version: version, algorithm: BackupTrustEvaluation.algorithm, authData: authData, count: 0),
            finishIndex: finishIndex)
    }

    /// Records the server's answers through the production `OperationRecording`, each in its own write, for at most
    /// `rounds` requests: every read answers the unsigned version, every write succeeds. Ends when the operation leaves its
    /// signature stages; returns the writes and where it went.
    func runAgainstAServerThatDropsTheSignature(rounds: Int) async throws -> SigningRun {
        let recording = OperationRecording(
            context: IdentityOperationContext(
                device: unit.own, sender: UnreachableServer(), editing: UnusedSecretEditing(), backupJobs: BackupJobs(),
                progress: UnusedBackupProgress(), creator: IntentCreator(kinds: unit.kinds)))
        var payload = start
        var writes = 0
        for _ in 0..<rounds {
            let step: IdentityOperationStep
            let response: IdentityOperationResponse
            switch payload.stage {
            case .backup(.signingRead), .backup(.signingConfirm):
                step = .backupRead
                response = .version(.version(unsigned))
            case .backup(.signingWrite):
                writes += 1
                step = .backupWrite
                response = .versionUpdated
            default:
                return SigningRun(writes: writes, position: payload.position)
            }
            let current = payload
            let result = try await unit.write { txn throws(StoreFailure) in try recording.record(step, response, current, in: &txn) }
            guard case .next(_, let next) = result else {
                return SigningRun(writes: writes, position: payload.position)
            }
            payload = next
        }
        return SigningRun(writes: writes, position: payload.position)
    }
}

/// What a run against the server did.
private struct SigningRun {
    /// The signature writes.
    let writes: Int
    /// The operation's position at the end.
    let position: OperationPosition
}
