import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricWork
import Foundation
import Testing

/// The backup key in `m.megolm_backup.v1` while another device resets the backup (EI 1.26's writer invariant: the key
/// there always opens a version that holds every key; the audit's S-3), against tuwunel through the scenario's sender.
/// Fabric decides once whether its held key opens the current version (`carryDecision`); just after that read, another
/// client creates a new version and writes its key under the key Fabric reads. Before, Fabric then wrote its own key, which
/// opens no current version, over that key, or removed it: the current version's key was gone from secret storage, and a
/// new Mac that entered the recovery key got a key that opens nothing.
extension IdentityOperationTests {
    /// Finish Setting Up's repair (`changeRecoveryKey(.currentDefault)`) stores every held secret under the default key:
    /// the other client's key, written there after Fabric's decision, stays, and the checker, given the recovery key, finds
    /// the configuration consistent with the other client's version, which that client signed with the account's master
    /// key as a device holding the identity does.
    @Test
    func aRepairNeverWritesItsBackupKeyOverOneWrittenSinceItsDecision() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            _ = try await scenario.enableBackup(identity)
            let keyId = try #require(try await scenario.checker.check(keys: [identity.keyBase64]).defaultKey)
            let unlocked = try await scenario.unlock(identity.recoveryKey)
            let device = scenario.device
            let master = try #require(try await Self.masterSeed(of: scenario))
            let other = Recorded<WinnerBackup>()
            device.sender.after(RequestMatch(.getRoomKeysVersionCurrent)) {
                let created = try WinnerBackup(try await scenario.driver.send("create_backup", ["master_seed": .string(master)]))
                other.record(created)
                try await scenario.driver.send(
                    "store_secret",
                    ["name": "m.megolm_backup.v1", "key_id": .string(keyId), "key": .string(identity.keyBase64), "secret": .string(created.privateKey)])
            }

            // Act
            let stored = try await scenario.journal(PreparedIdentityOperation.reencryptUnderDefault(unlocked), on: device)
            let report = try await scenario.checker.check(keys: [identity.keyBase64])

            // Assert
            let created = try #require(other.first)
            #expect(stored.status == .ended(.succeeded))
            #expect(report.problems == [])
            #expect(report.backup?.version == created.version)
            #expect(device.sender.hookFailures == [])
        }
    }

    /// A change of the recovery key (`changeRecoveryKey` to a new key) removes the old key's copies of what it re-encrypted:
    /// the other client's key, written under the old key after Fabric's decision, is neither re-encrypted (Fabric does not
    /// hold it) nor removed. The checker finds it under the old key only, opening the other client's version, which the
    /// old recovery key can still adopt.
    @Test
    func aRecoveryKeyChangeNeverRemovesABackupKeyWrittenSinceItsDecision() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            _ = try await scenario.enableBackup(identity)
            let oldKeyId = try #require(try await scenario.checker.check(keys: [identity.keyBase64]).defaultKey)
            let change = try PreparedIdentityOperation.changeRecoveryKey(to: .random)
            let newKey = try IdentityScenario.base64(of: try #require(change.recoveryKey))
            let device = scenario.device
            let other = Recorded<WinnerBackup>()
            device.sender.after(RequestMatch(.getRoomKeysVersionCurrent)) {
                let created = try WinnerBackup(try await scenario.driver.send("create_backup"))
                other.record(created)
                try await scenario.driver.send(
                    "store_secret",
                    ["name": "m.megolm_backup.v1", "key_id": .string(oldKeyId), "key": .string(identity.keyBase64), "secret": .string(created.privateKey)])
            }

            // Act
            let changed = try await scenario.journal(change, on: device)
            let report = try await scenario.checker.check(keys: [newKey])
            let underOld = try await scenario.checker.opened(by: identity.keyBase64)

            // Assert
            let created = try #require(other.first)
            #expect(changed.status == .ended(.succeeded))
            #expect(report.keyIds["m.megolm_backup.v1"] == [oldKeyId])
            #expect(
                underOld.filter { $0.name == "m.megolm_backup.v1" }
                    == [OpenedEntry(name: "m.megolm_backup.v1", keyId: oldKeyId, publicKey: created.publicKey)])
            #expect(device.sender.hookFailures == [])
        }
    }

    /// The same change, with the other client's key written under the old key later, just before Fabric switches the
    /// default: Fabric's copy under the new key has landed by then, and the removal of the old key's copy finds the other
    /// client's key. Fabric decides again, no longer carries its key, removes its own copy under the new key (it opens no
    /// current version) and leaves the other client's key under the old key, as the other test ends.
    @Test
    func aRecoveryKeyChangeThatFindsANewBackupKeyLateRemovesItsOwnCopy() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            _ = try await scenario.enableBackup(identity)
            let oldKeyId = try #require(try await scenario.checker.check(keys: [identity.keyBase64]).defaultKey)
            let change = try PreparedIdentityOperation.changeRecoveryKey(to: .random)
            let newKey = try IdentityScenario.base64(of: try #require(change.recoveryKey))
            let device = scenario.device
            let other = Recorded<WinnerBackup>()
            device.sender.before(RequestMatch(.setAccountData, targetContains: "m.secret_storage.default_key")) {
                let created = try WinnerBackup(try await scenario.driver.send("create_backup"))
                other.record(created)
                try await scenario.driver.send(
                    "store_secret",
                    ["name": "m.megolm_backup.v1", "key_id": .string(oldKeyId), "key": .string(identity.keyBase64), "secret": .string(created.privateKey)])
            }

            // Act
            let changed = try await scenario.journal(change, on: device)
            let report = try await scenario.checker.check(keys: [newKey])
            let underOld = try await scenario.checker.opened(by: identity.keyBase64)

            // Assert
            #expect(device.sender.hookFailures == [])
            #expect(changed.status == .ended(.succeeded))
            let created = try #require(other.first)
            #expect(report.keyIds["m.megolm_backup.v1"] == [oldKeyId])
            #expect(
                underOld.filter { $0.name == "m.megolm_backup.v1" }
                    == [OpenedEntry(name: "m.megolm_backup.v1", keyId: oldKeyId, publicKey: created.publicKey)])
        }
    }

    /// The seed of the master key Fabric holds, unpadded Base64, as the driver signs with it.
    static func masterSeed(of scenario: IdentityScenario) async throws -> String? {
        try await scenario.device.store.read { txn throws(StoreFailure) -> String? in
            guard case .found(let key) = try PrivateKeyStore.key(.master, in: txn) else {
                return nil
            }
            return key.material.secret.withSecretBytes { Base64.encode(Array($0)) }
        }
    }
}
