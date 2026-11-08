import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import Testing

/// What signing out of this Mac loses (EI 1.11's logout confirmation): the stored message keys no backup this Mac trusts
/// holds, and whether such a backup exists. Over a real account store with one room key.
@MainActor
@Suite(.scratchDirectory)
struct SignOutRiskTests {
    /// With no backup version every stored key is at risk and no trusted backup exists; once a version this Mac trusts
    /// is current the key stays at risk until it is uploaded to it; uploaded, nothing is at risk. A version this Mac
    /// does not trust holds nothing it can vouch for, so every key is at risk again, uploaded or not.
    @Test func keysAtRiskAreTheStoredKeysNoTrustedBackupHolds() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let secrets = try OlmAccountSecrets.generate()
        try await store.deliver(
            try Megolm.newOutbound(), in: try RoomId("!risk:example.org"), creator: PresentationStore.alice,
            evidence: .pendingDevice(curve25519: secrets.identityKey.publicKey, claimedEd25519: secrets.signingKey.publicKey), secrets: secrets)
        let version = try KnownBackupVersion(
            version: try BackupVersion("1"),
            rawAuthData: JSONValue.object(JSONObject(members: [JSONObject.Member(key: "public_key", value: .string(String(repeating: "A", count: 43)))])).encoded())

        // Act
        let noBackup = await SignOutRisk.read(from: store.readers)
        try await store.write { txn throws(StoreFailure) in
            try BackupStateStore.recordRead(.known(version), trust: .signedByMaster, in: &txn)
        }
        let waiting = await SignOutRisk.read(from: store.readers)
        try await store.write { txn throws(StoreFailure) in
            let generation = try BackupStateStore.current(in: txn).generation
            for session in try BackupEligibility.next(limit: 10, generation: generation, in: txn) {
                try BackupEligibility.markUploaded(session.session, rowVersion: session.rowVersion, generation: generation, in: &txn)
            }
        }
        let uploaded = await SignOutRisk.read(from: store.readers)
        try await store.write { txn throws(StoreFailure) in
            try BackupStateStore.recordRead(.known(version), trust: .untrusted, in: &txn)
        }
        let untrusted = await SignOutRisk.read(from: store.readers)

        // Assert
        #expect(noBackup == SignOutRisk(keysAtRisk: 1, trustedBackup: false, recoverySetUp: false))
        #expect(waiting == SignOutRisk(keysAtRisk: 1, trustedBackup: true, recoverySetUp: false))
        #expect(uploaded == SignOutRisk(keysAtRisk: 0, trustedBackup: true, recoverySetUp: false))
        #expect(untrusted == SignOutRisk(keysAtRisk: 1, trustedBackup: false, recoverySetUp: false))
        await store.release()
    }

    /// A trusted backup the account turned off (`m.key_backup` `enabled: false`) receives no key, so every stored key is
    /// at risk and no usable backup exists; and the recovery key can unlock the backup only once secret storage has a
    /// default key with its description.
    @Test func turnedOffBackupAndMissingRecoveryAreRead() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let secrets = try OlmAccountSecrets.generate()
        try await store.deliver(
            try Megolm.newOutbound(), in: try RoomId("!risk:example.org"), creator: PresentationStore.alice,
            evidence: .pendingDevice(curve25519: secrets.identityKey.publicKey, claimedEd25519: secrets.signingKey.publicKey), secrets: secrets)
        let version = try KnownBackupVersion(
            version: try BackupVersion("1"),
            rawAuthData: JSONValue.object(JSONObject(members: [JSONObject.Member(key: "public_key", value: .string(String(repeating: "A", count: 43)))])).encoded())
        try await store.write { txn throws(StoreFailure) in
            try BackupStateStore.recordRead(.known(version), trust: .signedByMaster, in: &txn)
            let generation = try BackupStateStore.current(in: txn).generation
            for session in try BackupEligibility.next(limit: 10, generation: generation, in: txn) {
                try BackupEligibility.markUploaded(session.session, rowVersion: session.rowVersion, generation: generation, in: &txn)
            }
        }
        let uploaded = await SignOutRisk.read(from: store.readers)

        // Act
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(
                SecurityAccountDataWrite.global, Parameters("m.key_backup", Array(#"{"enabled":false}"#.utf8)), effect: .changes([.accountData: [.account]]))
        }
        let turnedOff = await SignOutRisk.read(from: store.readers)
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(
                SecurityAccountDataWrite.global, Parameters("m.secret_storage.default_key", Array(#"{"key":"k1"}"#.utf8)),
                effect: .changes([.accountData: [.account]]))
            try txn.execute(
                SecurityAccountDataWrite.global, Parameters("m.secret_storage.key.k1", Array(#"{"algorithm":"m.secret_storage.v1.aes-hmac-sha2"}"#.utf8)),
                effect: .changes([.accountData: [.account]]))
        }
        let withRecovery = await SignOutRisk.read(from: store.readers)

        // Assert
        #expect(uploaded == SignOutRisk(keysAtRisk: 0, trustedBackup: true, recoverySetUp: false))
        #expect(turnedOff == SignOutRisk(keysAtRisk: 1, trustedBackup: false, recoverySetUp: false))
        #expect(withRecovery == SignOutRisk(keysAtRisk: 1, trustedBackup: false, recoverySetUp: true))
        await store.release()
    }
}
