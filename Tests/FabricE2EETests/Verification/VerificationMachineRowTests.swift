import FabricCore
import FabricCrypto
import FabricE2EE
import FabricProtocol
import FabricTestTime
import FabricWork
import Testing

/// Rows of the EI 1.24 transition table whose direction a Fabric-against-Fabric simulation cannot check, because
/// both sides apply the same rule: which of two simultaneous starts is ignored, read against the spec ("the
/// `m.key.verification.start` event sent by the user with the lexicographically largest user ID should be
/// ignored", then the device ID for one user, end_to_end_encryption.md), with fixed IDs whose device order
/// disagrees with their user order; when self-verification counts as verified (C68); and what an in-room event
/// DC could not send does to the flow (CR-W7-9), which no peer ever sees. Weaker oracle: the spec's text read by
/// Fabric; neither nio nor the vodozemac driver resolves simultaneous starts.
struct VerificationMachineRowTests {
    /// Alice (`@alice`, device `ZZZDEV`) started SAS and bob (`@bob`, device `AAADEV`) started too: bob's user ID
    /// is the larger, so alice ignores bob's start, sends nothing and keeps waiting for the accept of hers.
    @Test func simultaneousStartFromTheLargerUserIdIsIgnored() throws {
        // Arrange
        var generator = SplitMix64(seed: 21)
        let alice = try PartyKeys(user: "@alice:fabric.test", device: "ZZZDEV", using: &generator)
        let bob = try PartyKeys(user: "@bob:fabric.test", device: "AAADEV", using: &generator)
        var party = try MachineFixtures.party(alice, peer: bob, peerDevice: bob.device, pinned: nil, phase: MachineFixtures.readyForEverything, using: &generator)
        _ = party.apply(.action(.startSas))
        let started = party.state.phase
        let theirs = MachineFixtures.message(
            .start(VerificationStart(fromDevice: bob.device, method: .sasV1(VerificationMachine.offer))), from: bob.user, flow: party.identity.id)

        // Act
        let transition = party.apply(.message(theirs))

        // Assert
        #expect(transition.disposition == .ignored(.notApplicable))
        #expect(transition.effects.isEmpty)
        #expect(party.state.phase == started)
        guard case .sasNegotiating(.startSent) = started else {
            Issue.record("alice did not start: \(started)")
            return
        }
    }

    /// Bob (`@bob`, device `AAADEV`) started SAS and alice (`@alice`, device `ZZZDEV`) started too: bob's own start
    /// is the one from the larger user ID, so bob drops it and accepts alice's, as the accepter.
    @Test func simultaneousStartFromTheSmallerUserIdIsAccepted() throws {
        // Arrange
        var generator = SplitMix64(seed: 22)
        let alice = try PartyKeys(user: "@alice:fabric.test", device: "ZZZDEV", using: &generator)
        let bob = try PartyKeys(user: "@bob:fabric.test", device: "AAADEV", using: &generator)
        var party = try MachineFixtures.party(bob, peer: alice, peerDevice: alice.device, pinned: nil, phase: MachineFixtures.readyForEverything, using: &generator)
        _ = party.apply(.action(.startSas))
        let theirs = MachineFixtures.message(
            .start(VerificationStart(fromDevice: alice.device, method: .sasV1(VerificationMachine.offer))), from: alice.user, flow: party.identity.id)

        // Act
        let transition = party.apply(.message(theirs))

        // Assert
        #expect(transition.disposition == .applied)
        guard case .sasNegotiating(.acceptSent(let agreement)) = transition.phase, case .send(.accept(let accept), to: .peer) = transition.effects.first
        else {
            Issue.record("bob did not accept alice's start: \(transition.phase)")
            return
        }
        #expect(agreement.side == .accepter)
        #expect(agreement.canonicalStart == theirs.canonicalContent)
        #expect(Sas.commitmentMatches(accept.commitment, publicKey: party.secrets.ephemeral.publicKey, canonicalStartContent: theirs.canonicalContent) == .equal)
    }

    /// Two devices of one user start at once: the start from the larger device ID (`ZZZDEV`) is ignored by
    /// `AAADEV`, and `ZZZDEV` accepts the start from `AAADEV`.
    @Test func simultaneousStartOfOneUserIsDecidedByDeviceId() throws {
        // Arrange
        var generator = SplitMix64(seed: 23)
        let smaller = try PartyKeys(user: "@alice:fabric.test", device: "AAADEV", using: &generator)
        let larger = PartyKeys(user: smaller.user, device: try DeviceId("ZZZDEV"), deviceKey: try Ed25519PrivateKey.generate(using: &generator), master: smaller.master)
        var low = try MachineFixtures.party(smaller, peer: larger, peerDevice: larger.device, pinned: nil, phase: MachineFixtures.readyForEverything, using: &generator)
        var high = try MachineFixtures.party(larger, peer: smaller, peerDevice: smaller.device, pinned: nil, phase: MachineFixtures.readyForEverything, using: &generator)
        let lowStart = try #require(low.outgoing(low.apply(.action(.startSas))).first)
        let highStart = try #require(high.outgoing(high.apply(.action(.startSas))).first)

        // Act
        let atLow = low.apply(.message(highStart))
        let atHigh = high.apply(.message(lowStart))

        // Assert
        #expect(atLow.disposition == .ignored(.notApplicable))
        #expect(atLow.effects.isEmpty)
        guard case .sasNegotiating(.acceptSent) = atHigh.phase else {
            Issue.record("the larger device did not accept: \(atHigh.phase)")
            return
        }
    }

    /// The verifier sent only the self-signing key: this device signs itself and the signature is read back, yet
    /// the flow keeps waiting for the master and user-signing keys instead of reporting verified; it is verified
    /// only when the last of them arrives (C68).
    @Test func selfSignatureWithSecretsStillMissingIsNotVerified() throws {
        // Arrange
        var generator = SplitMix64(seed: 24)
        let alice = try MachineFixtures.alice(using: &generator)
        let other = PartyKeys(user: alice.user, device: try DeviceId("OTHERDEV"), deviceKey: alice.deviceKey, master: alice.master)
        let subjects = VerifiedSubjects(user: alice.user, device: other.device, masterKey: alice.master.publicKey)
        let waiting = VerificationPhase.awaitingSecrets(
            PendingSecrets(
                subjects: subjects, requested: [.crossSigningMaster, .crossSigningSelfSigning, .crossSigningUserSigning],
                received: [.crossSigningSelfSigning], selfSignature: .uploading))
        var party = try MachineFixtures.party(alice, peer: other, peerDevice: other.device, pinned: nil, phase: waiting, using: &generator)

        // Act
        let signed = party.apply(.signaturesConfirmed([.ownDevice]))
        let masterArrived = party.apply(.secretStored(.crossSigningMaster))
        let lastArrived = party.apply(.secretStored(.crossSigningUserSigning))

        // Assert
        guard case .awaitingSecrets(let pending) = signed.phase else {
            Issue.record("the read-back ended the flow: \(signed.phase)")
            return
        }
        #expect(pending.selfSignature == .confirmed)
        #expect(pending.received == [.crossSigningSelfSigning])
        #expect(signed.effects == [.refreshDeviceLists([alice.user])])
        guard case .awaitingSecrets = masterArrived.phase else {
            Issue.record("the flow ended with the user-signing key missing: \(masterArrived.phase)")
            return
        }
        #expect(lastArrived.phase == .done(.verified(subjects)))
    }

    /// The self-signature was read back but the master key never came: the deadline ends the flow
    /// `verifiedWithoutSecrets` naming it, and a retry asks for it alone (C68).
    @Test func confirmedSelfSignatureMissingSecretEndsWithoutSecretsAtDeadline() throws {
        // Arrange
        var generator = SplitMix64(seed: 25)
        let alice = try MachineFixtures.alice(using: &generator)
        let other = PartyKeys(user: alice.user, device: try DeviceId("OTHERDEV"), deviceKey: alice.deviceKey, master: alice.master)
        let pinned = PinnedKeys(device: other.device, deviceKey: other.deviceKey.publicKey, masterKey: alice.master.publicKey)
        let waiting = VerificationPhase.awaitingSecrets(
            PendingSecrets(
                subjects: VerifiedSubjects(user: alice.user, device: other.device, masterKey: alice.master.publicKey),
                requested: [.crossSigningMaster, .crossSigningSelfSigning], received: [.crossSigningSelfSigning], selfSignature: .confirmed))
        var party = try MachineFixtures.party(alice, peer: other, peerDevice: other.device, pinned: pinned, phase: waiting, using: &generator)

        // Act
        let timedOut = party.apply(.deadlinePassed)
        let retried = party.apply(.action(.retrySecretTransfer))

        // Assert
        #expect(timedOut.phase == .done(.verifiedWithoutSecrets(missing: [.crossSigningMaster])))
        #expect(retried.effects.first == .requestSecrets([.crossSigningMaster], from: other.device))
    }

    /// One of our in-room events of a ready flow failed for good in DC's send pipeline: the flow ends
    /// `done(.failed(.notSent))` with the send's reason and sends nothing, since the chat that refused the event
    /// cannot carry a cancellation either.
    @Test func unsentEventEndsAnOpenFlowWithoutSendingAnything() throws {
        // Arrange
        var generator = SplitMix64(seed: 26)
        let alice = try PartyKeys(user: "@alice:fabric.test", device: "ALICEDEV", using: &generator)
        let bob = try PartyKeys(user: "@bob:fabric.test", device: "BOBDEV", using: &generator)
        var party = try MachineFixtures.party(alice, peer: bob, peerDevice: bob.device, pinned: nil, phase: MachineFixtures.readyForEverything, using: &generator)
        let reason = TerminalReason.rejected(try ErrorCode("M_FORBIDDEN"))

        // Act
        let transition = party.apply(.sendFailed(reason))

        // Assert
        #expect(transition.disposition == .applied)
        #expect(transition.effects.isEmpty)
        #expect(party.state.phase == .done(.failed(.notSent(reason))))
    }

    /// The keys are already verified and the self-signature is uploading when one of our in-room events (the
    /// `done`) fails to send: the flow keeps its phase, since a lost event does not undo a verification.
    @Test func unsentEventAfterTheKeysAreVerifiedChangesNothing() throws {
        // Arrange
        var generator = SplitMix64(seed: 27)
        let alice = try MachineFixtures.alice(using: &generator)
        let other = PartyKeys(user: alice.user, device: try DeviceId("OTHERDEV"), deviceKey: alice.deviceKey, master: alice.master)
        let subjects = VerifiedSubjects(user: alice.user, device: other.device, masterKey: alice.master.publicKey)
        let waiting = VerificationPhase.awaitingSecrets(
            PendingSecrets(subjects: subjects, requested: [.crossSigningMaster], received: [], selfSignature: .uploading))
        var party = try MachineFixtures.party(alice, peer: other, peerDevice: other.device, pinned: nil, phase: waiting, using: &generator)

        // Act
        let transition = party.apply(.sendFailed(.rejected(try ErrorCode("M_FORBIDDEN"))))

        // Assert
        #expect(transition.disposition == .ignored(.notApplicable))
        #expect(transition.effects.isEmpty)
        #expect(party.state.phase == waiting)
    }
}
