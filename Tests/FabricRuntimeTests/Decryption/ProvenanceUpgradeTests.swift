import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Testing

/// Provenance upgrades and what readers learn of them (EI 1.16 step 4, 1.21, 1.23): authenticity is computed at
/// read time, so every upgrade must publish a `trust` change, and a pending evidence left by an authenticating
/// copy must still be resolved when the device list arrives.
@Suite(.scratchDirectory)
struct ProvenanceUpgradeTests {
    /// EI 1.21, 1.23: a direct key that authenticates a session held from backup publishes `trust` for the
    /// session's owner in its commit, so a shield computed from the backup provenance is re-read.
    @Test func directKeyAuthenticatingABackupSessionPublishesTrustForItsOwner() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let creator = try UnitCreator.of(bob)
        let session = try Megolm.newOutbound()
        _ = try await unit.deliver(session, creator: creator, provenance: .backup(try BackupVersion("3")))
        let evidence = SenderEvidence.pendingDevice(curve25519: creator.curve, claimedEd25519: creator.ed25519)

        // Act
        let committed = try await Self.deliver(session, creator: creator, provenance: .direct(evidence), in: unit)

        // Assert
        #expect(committed.value.authenticated == 1)
        #expect(committed.record.changes.scopes(of: .trust) == [.user(bob)])
        #expect(try await Self.provenance(of: session, in: unit) == .direct(evidence))
    }

    /// EI 1.16 step 4: a session first held from backup, then authenticated by a direct key whose device list had
    /// not arrived, has its pending evidence upgraded to the device when the list arrives, in a commit that
    /// publishes `trust` for the owner.
    @Test func pendingEvidenceLeftByAnAuthenticatingKeyIsUpgradedWhenTheListArrives() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let phone = try DeviceId("PHONE")
        let secrets = try OlmAccountSecrets.generate()
        let creator = UnitCreator(user: bob, curve: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey)
        let session = try Megolm.newOutbound()
        _ = try await unit.deliver(session, creator: creator, provenance: .backup(try BackupVersion("3")))
        let pending = SenderEvidence.pendingDevice(curve25519: creator.curve, claimedEd25519: creator.ed25519)
        _ = try await unit.deliver(session, creator: creator, provenance: .direct(pending))
        let listing = try UnitCrossSigning.create(for: bob).deviceKeys(phone, secrets: secrets, crossSigned: false)
        let listed = DeviceKeysQueryResult(
            failedServers: [], devices: [bob: [phone: .valid(listing, listing.received ?? RawJSON(bytes: listing.jsonValue().encoded()))]],
            masterKeys: [:], selfSigningKeys: [:], userSigningKeys: [:])
        let tracker = DeviceTracker(creator: unit.creator)
        try await unit.write { txn throws(StoreFailure) in _ = try tracker.track([bob], in: &txn) }

        // Act
        let committed = try await CryptoStore.write(unit.unit.bound.writer) { txn throws(StoreFailure) in
            try DeviceQueryApplication.apply(listed, to: try TrackedUserStore.pendingQueries(limit: 10, in: txn), validation: .never, in: &txn)
        }

        // Assert
        #expect(committed.value.upgradedEvidence == 1)
        #expect(committed.record.changes.scopes(of: .trust).contains(.user(bob)))
        #expect(
            try await Self.provenance(of: session, in: unit)
                == .direct(.device(phone, curve25519: creator.curve, ed25519: creator.ed25519)))
    }

    /// Delivers Fabric's own inbound copy of `session` from index 0 in a commit whose record is returned.
    static func deliver(
        _ session: MegolmOutboundState, creator: UnitCreator, provenance: SessionProvenance, in unit: DecryptionUnit
    ) async throws -> Committed<DeliverySummary> {
        let state = try Megolm.inbound(importing: try Megolm.export(Megolm.inbound(fromOutbound: session), at: MessageIndex(0)))
        let decryption = unit.decryption
        let room = unit.room
        return try await CryptoStore.write(unit.unit.bound.writer) { txn throws(StoreFailure) in
            let sender = InboundSender(curve: creator.curve, user: try txn.intern(creator.user), claimedEd25519: creator.ed25519)
            return try decryption.deliver(
                [InboundCopy(state: state, room: try txn.intern(room), sender: sender, provenance: provenance, sharedHistory: .notShared)],
                in: &txn)
        }
    }

    /// The stored provenance of `session`.
    static func provenance(of session: MegolmOutboundState, in unit: DecryptionUnit) async throws -> SessionProvenance? {
        try await unit.read { snapshot throws(StoreFailure) in
            guard case .found(let stored) = try InboundMegolmStore.session(session.sessionId, in: snapshot) else {
                return nil
            }
            return try SessionProvenance(stored: stored.provenance)
        }
    }
}
