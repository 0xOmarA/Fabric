import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricWork
import Foundation
import Testing

/// The key in `m.megolm_backup.v1` across two Fabric devices of one account (EI 1.26's writer invariant: the key there
/// always opens a version that holds every key; 1.27, 1.28 step 12). The Mac resets the backup while the phone still
/// holds the replaced version's key; a recovery-key change or a repair on the phone must leave the current version's
/// copy where it is. A reset of the identity carries the backup forward, removes a key that opens no version when none
/// exists, and, run on a device that holds no key of the backup, leaves the old copy for an adoption by the old recovery
/// key or a reset of the backup with the counted consent. A device that holds no key of a trusted backup is told so.
extension IdentityOperationTests {
    /// A device that missed a backup reset changes the recovery key: the phone holds the replaced version's key, which
    /// opens no current version, so it is not written under the new key, and the old key's copy of the current version's
    /// key stays (it is the only one): the checker finds it under the old key only, and both devices' verdicts say the
    /// backup key is under an older recovery key, never `consistent`. The phone then repairs it: the old recovery key
    /// yields the backup key alone (its cross-signing copies are gone), the re-encryption stores it under the new key, and
    /// removing the old copy leaves the checker and both verdicts consistent.
    @Test
    func changingTheRecoveryKeyWithAReplacedBackupKeyKeepsTheCurrentVersionsCopy() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let setup = try await Self.phoneHoldingTheReplacedBackupKey(in: scenario)
            let change = try PreparedIdentityOperation.changeRecoveryKey(to: .random)
            let newRecoveryKey = try #require(change.recoveryKey)
            let newKey = try IdentityScenario.base64(of: newRecoveryKey)
            let oldId = try SecretStorageKeyId(setup.oldKeyId)

            // Act
            let changed = try await scenario.journal(change, on: setup.phone)
            let report = try await scenario.checker.check(keys: [newKey])
            let underOld = try await scenario.checker.opened(by: setup.identity.keyBase64)
            let macVerdict = try await scenario.verdict()
            let phoneVerdict = try await scenario.verdict(on: setup.phone)
            let older = try await scenario.unlock(setup.identity.recoveryKey, on: setup.phone)
            let adopted = try await scenario.journal(PreparedIdentityOperation.adoptBackupKey(older), on: setup.phone)
            let current = try await scenario.unlock(newRecoveryKey, on: setup.phone)
            let stored = try await scenario.journal(PreparedIdentityOperation.reencryptUnderDefault(current), on: setup.phone)
            let copies = try await scenario.verdict(on: setup.phone)
            let removed = try await scenario.journal(PreparedIdentityOperation.removeOtherCopies(of: .megolmBackupV1, under: [oldId]), on: setup.phone)
            let repaired = try await scenario.checker.check(keys: [newKey])
            let macRepaired = try await scenario.verdict()
            let phoneRepaired = try await scenario.verdict(on: setup.phone)

            // Assert
            #expect(setup.phoneBefore == .backupKeyMismatchesBackupVersion)
            #expect(changed.status == .ended(.succeeded))
            #expect(report.keyIds["m.megolm_backup.v1"] == [setup.oldKeyId])
            #expect(report.problems.contains("m.megolm_backup.v1 has no copy under the default key"), "\(report.problems)")
            #expect(underOld.filter { $0.name == "m.megolm_backup.v1" } == [OpenedEntry(name: "m.megolm_backup.v1", keyId: setup.oldKeyId, publicKey: setup.publicKey)])
            #expect(macVerdict == .secretEncryptedWithNonDefaultKey(.megolmBackupV1, oldId))
            #expect(phoneVerdict == .secretEncryptedWithNonDefaultKey(.megolmBackupV1, oldId))
            #expect(adopted.status == .ended(.succeeded))
            #expect(stored.status == .ended(.succeeded))
            #expect(copies == .secretAlsoEncryptedUnderOtherKeys(.megolmBackupV1, [oldId]))
            #expect(removed.status == .ended(.succeeded))
            #expect(repaired.problems == [])
            #expect(repaired.backup?.version == setup.version)
            #expect(macRepaired == .consistent)
            #expect(phoneRepaired == .consistent)
        }
    }

    /// The same phone runs Finish Setting Up's repair (`changeRecoveryKey(.currentDefault)`) with the current recovery
    /// key: its held key opens no current version, so the default key's copy of the current version's key is not
    /// overwritten. The checker, given that key, finds the configuration consistent, the Mac's verdict is `consistent`
    /// and the phone's still asks for the key it lacks.
    @Test
    func storingHeldSecretsWithAReplacedBackupKeyKeepsTheCurrentVersionsCopy() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let setup = try await Self.phoneHoldingTheReplacedBackupKey(in: scenario)
            let unlocked = try await scenario.unlock(setup.identity.recoveryKey, on: setup.phone)

            // Act
            let stored = try await scenario.journal(PreparedIdentityOperation.reencryptUnderDefault(unlocked), on: setup.phone)
            let report = try await scenario.checker.check(keys: [setup.identity.keyBase64])
            let macVerdict = try await scenario.verdict()
            let phoneVerdict = try await scenario.verdict(on: setup.phone)

            // Assert
            #expect(stored.status == .ended(.succeeded))
            #expect(report.problems == [])
            #expect(report.backup?.version == setup.version)
            #expect(macVerdict == .consistent)
            #expect(phoneVerdict == .backupKeyMismatchesBackupVersion)
        }
    }

    /// Another client replaced the backup key in secret storage with one that opens no version. A new device enters the
    /// recovery key: the identity is adopted, but not that key, so the device holds no key of the trusted backup and its
    /// verdict is `backupKeyNotHeld` (enter the key or reset the backup), never `consistent`; the checker agrees the
    /// stored key opens nothing. The device resets the backup with the recovery key, after which the checker and its
    /// verdict find the configuration consistent.
    @Test
    func aDeviceThatHoldsNoKeyOfATrustedBackupIsToldSo() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try await scenario.enableBackup(identity)
            let before = try await scenario.checker.check(keys: [identity.keyBase64])
            let defaultId = try #require(before.defaultKey)
            try await scenario.driver.send(
                "store_secret",
                [
                    "name": "m.megolm_backup.v1", "key_id": .string(defaultId), "key": .string(identity.keyBase64),
                    "secret": .string(Base64.encode(Array(repeating: UInt8(7), count: 32))), "mode": "replace",
                ])
            let phone = try await scenario.secondFabricDevice()
            let unlocked = try await scenario.unlock(identity.recoveryKey, on: phone)

            // Act
            let adopted = try await scenario.journal(PreparedIdentityOperation.adoptIdentity(unlocked), on: phone)
            let heldBackupKey = try await phone.heldKeys()[.backupDecryption]
            let report = try await scenario.checker.check(keys: [identity.keyBase64])
            let verdict = try await scenario.verdict(on: phone)
            let reset = try await scenario.journal(try PreparedIdentityOperation.resetBackup(.restoreFirst, defaultKey: unlocked), on: phone)
            let repaired = try await scenario.checker.check(keys: [identity.keyBase64])
            let repairedVerdict = try await scenario.verdict(on: phone)

            // Assert
            #expect(adopted.status == .ended(.succeeded))
            #expect(heldBackupKey == nil)
            #expect(report.problems == ["m.megolm_backup.v1 under the default key does not derive the published key"])
            #expect(verdict == .backupKeyNotHeld)
            #expect(verdict.repair == .adoptBackupKeyOrResetBackup)
            #expect(reset.status == .ended(.succeeded))
            #expect(repaired.problems == [])
            #expect(repaired.backup?.version != old.rawValue)
            #expect(repairedVerdict == .consistent)
        }
    }

    /// EI 1.28 step 12 (b): another client deleted the backup and left its key in secret storage. The reset finds no
    /// version, so it removes that copy, which opens nothing, with the others under the replaced key: no backup key is
    /// left under the old key, the old recovery key opens nothing, and the verdict is `consistent`, whose way to a backup
    /// is turning it on.
    @Test
    func resetIdentityWithoutABackupRemovesTheBackupKeyThatOpensNothing() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let old = try await scenario.enableBackup(identity)
            try await scenario.driver.send("delete_backup", ["version": .string(old.rawValue)])
            let reset = try PreparedIdentityOperation.resetIdentity()

            // Act
            let outcome = try await scenario.settled(try await scenario.device.perform(reset))
            let backupKey = Self.keyIds(of: try await scenario.accountData("m.megolm_backup.v1"))
            let underOld = try await scenario.checker.opened(by: identity.keyBase64)
            let report = try await scenario.checker.check(keys: [try IdentityScenario.base64(of: try #require(reset.recoveryKey))])
            let verdict = try await scenario.verdict()

            // Assert
            #expect(outcome == .succeeded || outcome == .removed, "\(outcome)")
            #expect(backupKey == [])
            #expect(underOld == [])
            #expect(report.backup == nil)
            #expect(report.problems == [])
            #expect(verdict == .consistent)
        }
    }

    /// EI 1.28 step 12 (c): a user who lost every device resets the identity on a new Mac while the backup holds keys.
    /// The new Mac holds no key of it, so the old key's copy stays (the only copy), and the verdict asks for the older
    /// key. Entering it adopts the backup key alone (the old identity's secrets are gone) and signs the version with the
    /// new master key; the re-encryption stores it under the new key, and removing the old copy leaves the checker and
    /// the verdict consistent, the backup with all its keys.
    @Test
    func resetIdentityOnANewMacRecoversTheBackupKeyWithTheOldRecoveryKey() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let setup = try await Self.newMacResetWhileTheBackupHoldsKeys(in: scenario)
            let oldId = try SecretStorageKeyId(setup.oldKeyId)

            // Act
            let older = try await scenario.unlock(setup.identity.recoveryKey, on: setup.mac)
            let adoptedIdentity = try await scenario.journal(PreparedIdentityOperation.adoptIdentity(older), on: setup.mac)
            let adopted = try await scenario.journal(PreparedIdentityOperation.adoptBackupKey(older), on: setup.mac)
            let current = try await scenario.unlock(setup.newRecoveryKey, on: setup.mac)
            let stored = try await scenario.journal(PreparedIdentityOperation.reencryptUnderDefault(current), on: setup.mac)
            let removed = try await scenario.journal(PreparedIdentityOperation.removeOtherCopies(of: .megolmBackupV1, under: [oldId]), on: setup.mac)
            let report = try await scenario.checker.check(keys: [setup.newKey])
            let verdict = try await scenario.verdict(on: setup.mac)

            // Assert
            #expect(setup.verdict == .secretEncryptedWithNonDefaultKey(.megolmBackupV1, oldId))
            #expect(setup.verdict.repair == .reencryptUnderDefault(obtaining: .megolmBackupV1, from: oldId))
            #expect(setup.report.keyIds["m.megolm_backup.v1"] == [setup.oldKeyId])
            #expect(adoptedIdentity.status == .ended(.secretsDoNotMatchIdentity))
            #expect(adopted.status == .ended(.succeeded))
            #expect(stored.status == .ended(.succeeded))
            #expect(removed.status == .ended(.succeeded))
            #expect(report.problems == [])
            #expect(report.backup == CheckedBackup(version: setup.version, count: Self.keysInBackup, signedByMaster: true))
            #expect(verdict == .consistent)
        }
    }

    /// The same new Mac without the old recovery key: Reset Key Backup asks for the consent that names the server's count
    /// of keys only the old backup holds, and nothing changes until the user gives it; with it, the reset replaces the
    /// backup, stores the new key under the new recovery key and removes the old copy, and the checker and the verdict
    /// find the configuration consistent.
    @Test
    func resetIdentityOnANewMacResetsTheBackupWithTheCountedConsent() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let setup = try await Self.newMacResetWhileTheBackupHoldsKeys(in: scenario)
            let current = try await scenario.unlock(setup.newRecoveryKey, on: setup.mac)

            // Act
            let asked = try await scenario.journal(try PreparedIdentityOperation.resetBackup(.restoreFirst, defaultKey: current), on: setup.mac)
            let request = try await setup.mac.store.read { txn throws(StoreFailure) in try IdentityOperations.consentRequest(of: asked.id, in: txn) }
            let untouched = try await scenario.checker.check(keys: [setup.newKey])
            let reset = try await scenario.journal(
                try PreparedIdentityOperation.resetBackup(.acceptedLoss(keysAtRisk: Self.keysInBackup), defaultKey: current), on: setup.mac)
            let report = try await scenario.checker.check(keys: [setup.newKey])
            let verdict = try await scenario.verdict(on: setup.mac)

            // Assert
            #expect(asked.status == .ended(.consentRequired))
            #expect(request == .keysAtRisk(Self.keysInBackup))
            #expect(untouched.backup?.version == setup.version)
            #expect(reset.status == .ended(.succeeded))
            #expect(report.problems == [])
            #expect(report.backup?.version != setup.version)
            #expect(report.keyIds["m.megolm_backup.v1"] == [setup.newKeyId])
            #expect(verdict == .consistent)
        }
    }

    /// The key IDs of a secret's `encrypted` map; none for an absent document or map.
    static func keyIds(of content: JSONObject?) -> [String] {
        guard case .some(.object(let map)) = content?["encrypted"] else {
            return []
        }
        return map.members.map(\.key.rawValue).sorted()
    }

    /// The keys the other device uploads to the backup before the new Mac's reset.
    static let keysInBackup: Int64 = 5

    /// Fabric (the Mac) set up recovery and the backup V; the phone, a second Fabric device, entered the recovery key and
    /// holds V's key; then the Mac reset the backup with the recovery key, so V' is current, its key is under the
    /// default key, and V is gone. The phone's verdict is read once.
    static func phoneHoldingTheReplacedBackupKey(in scenario: IdentityScenario) async throws -> ReplacedBackupKey {
        let identity = try await scenario.establishIdentity()
        let old = try await scenario.enableBackup(identity)
        let phone = try await scenario.secondFabricDevice()
        let unlocked = try await scenario.unlock(identity.recoveryKey, on: phone)
        let adopted = try await scenario.journal(PreparedIdentityOperation.adoptIdentity(unlocked), on: phone)
        guard adopted.status == .ended(.succeeded) else {
            throw IdentitySetupError.operationDidNotSucceed("adoptIdentity on the phone", "\(adopted.status)")
        }
        let replaced = try await reset(old, defaultKey: try await scenario.unlock(identity.recoveryKey), in: scenario)
        guard replaced == .succeeded || replaced == .removed else {
            throw IdentitySetupError.operationDidNotSucceed("resetBackup on the Mac", "\(replaced)")
        }
        let current = try await scenario.driver.send("get_backup_version").member("version")
        let before = try await scenario.checker.check(keys: [identity.keyBase64])
        return ReplacedBackupKey(
            identity: identity, phone: phone, version: try current.decode(String.self, at: "version"),
            publicKey: try current.member("auth_data").decode(String.self, at: "public_key"), oldKeyId: try #require(before.defaultKey),
            phoneBefore: try await scenario.verdict(on: phone))
    }

    /// Fabric set up recovery and the backup, into which the other device uploads `keysInBackup` keys; then a new Mac, a
    /// second Fabric device that holds nothing, resets the identity. Its verdict and the checker's report (given the new
    /// key) are read once.
    static func newMacResetWhileTheBackupHoldsKeys(in scenario: IdentityScenario) async throws -> NewMacReset {
        let identity = try await scenario.establishIdentity()
        let version = try await scenario.enableBackup(identity)
        let current = try await scenario.driver.send("get_backup_version").member("version")
        let publicKey = try current.member("auth_data").decode(String.self, at: "public_key")
        try await scenario.driver.send(
            "upload_backup_keys",
            ["version": .string(version.rawValue), "public_key": .string(publicKey), "count": .number(JSONNumber(keysInBackup)), "room": "!backup:fabric.test"])
        let before = try await scenario.checker.check(keys: [identity.keyBase64])
        let mac = try await scenario.secondFabricDevice()
        let reset = try PreparedIdentityOperation.resetIdentity()
        let newRecoveryKey = try #require(reset.recoveryKey)
        let ran = try await scenario.journal(reset, on: mac)
        guard ran.status == .ended(.succeeded) else {
            throw IdentitySetupError.operationDidNotSucceed("resetIdentity on the new Mac", "\(ran.status)")
        }
        let newKey = try IdentityScenario.base64(of: newRecoveryKey)
        let report = try await scenario.checker.check(keys: [newKey])
        return NewMacReset(
            identity: identity, mac: mac, version: version.rawValue, oldKeyId: try #require(before.defaultKey), newRecoveryKey: newRecoveryKey,
            newKey: newKey, newKeyId: try #require(report.defaultKey), report: report, verdict: try await scenario.verdict(on: mac))
    }
}

/// The Mac reset the backup while the phone held the replaced version's key.
struct ReplacedBackupKey: Sendable {
    /// The recovery the Mac set up.
    let identity: EstablishedIdentity
    /// The phone.
    let phone: IdentityDevice
    /// The current version.
    let version: String
    /// Its public key.
    let publicKey: String
    /// The default key's ID.
    let oldKeyId: String
    /// The phone's verdict before the test acts.
    let phoneBefore: CryptoConfigurationVerdict
}

/// A new Mac reset the identity while the backup held keys.
struct NewMacReset: Sendable {
    /// The recovery the first Mac set up.
    let identity: EstablishedIdentity
    /// The new Mac.
    let mac: IdentityDevice
    /// The backup version.
    let version: String
    /// The replaced default key's ID.
    let oldKeyId: String
    /// The new recovery key.
    let newRecoveryKey: RecoveryKeyText
    /// Its key as unpadded Base64.
    let newKey: String
    /// Its key ID.
    let newKeyId: String
    /// The checker's report after the reset, given the new key.
    let report: CheckerReport
    /// The new Mac's verdict after the reset.
    let verdict: CryptoConfigurationVerdict
}
