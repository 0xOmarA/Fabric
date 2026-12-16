import FabricCore
import FabricCrypto
import FabricE2EE
import FabricProtocol
import FabricTestTime
import Testing

/// Why this device cancelled (EI 1.24): a mismatch it found is never the user's cancel, the same device asking again
/// cancels every open attempt with it, and a placeholder for this device's own unrecorded in-room request never sends
/// anything. Weaker oracle: Fabric's own machine on both sides.
struct VerificationCancelCauseTests {
    /// A SAS MAC over keys other than the stored ones ends as `sasMacMismatch`, and an accepter key that does not
    /// match its commitment ends as `commitmentMismatch`; neither reads as the user's cancel.
    @Test func sasMacMismatchAndCommitmentMismatchAreNotUserCancels() throws {
        // Arrange
        var generator = SplitMix64(seed: 40)
        let alice = try MachineFixtures.alice(using: &generator)
        let bob = try MachineFixtures.bob(using: &generator)
        let bobEphemeral = try Curve25519PrivateKey.generate(using: &generator)
        let pinned = PinnedKeys(device: bob.device, deviceKey: bob.deviceKey.publicKey, masterKey: nil)
        let confirmedPhase = VerificationPhase.sasConfirmed(SasConfirmation(agreement: MachineFixtures.agreement(mac: .v2), theirKey: bobEphemeral.publicKey))
        var macParty = try MachineFixtures.party(alice, peer: bob, peerDevice: bob.device, pinned: pinned, phase: confirmedPhase, using: &generator)
        let wrongKey = MacKey(id: "ed25519:\(bob.device.rawValue)", key: alice.deviceKey.publicKey.base64)
        let wrongMac = try MachineFixtures.peerMac(keys: [wrongKey], method: .hkdfHmacSha256V2, bobEphemeral: bobEphemeral, alice: macParty, bob: bob)
        let starter = SasAgreement(
            side: .starter(commitment: "bm90IHRoZSBjb21taXRtZW50"), keyAgreement: .curve25519HkdfSha256, mac: .v2, shortCodes: [.emoji],
            canonicalStart: Array("{}".utf8))
        var commitmentParty = try MachineFixtures.party(
            alice, peer: bob, peerDevice: bob.device, pinned: pinned, phase: .sasNegotiating(.keySent(starter)), using: &generator)
        let key = MachineFixtures.message(.key(SasKey(key: bobEphemeral.publicKey.base64)), from: bob.user, flow: commitmentParty.identity.id)

        // Act
        let macEnd = macParty.apply(.message(MachineFixtures.message(.mac(wrongMac), from: bob.user, flow: macParty.identity.id)))
        let commitmentEnd = commitmentParty.apply(.message(key))

        // Assert
        #expect(macEnd.phase == .done(.cancelled(by: .local(.sasMacMismatch), code: .keyMismatch)))
        #expect(macEnd.cancelCodes == [.keyMismatch])
        #expect(commitmentEnd.phase == .done(.cancelled(by: .local(.commitmentMismatch), code: .mismatchedCommitment)))
        #expect(commitmentEnd.cancelCodes == [.mismatchedCommitment])
    }

    /// The user's Cancel ends as the user's cancel with `m.user`, and their They Don't Match as `codesDiffer` with
    /// `m.mismatched_sas`.
    @Test func userCancelStaysUserCancel() throws {
        // Arrange
        var generator = SplitMix64(seed: 41)
        let alice = try MachineFixtures.alice(using: &generator)
        let bob = try MachineFixtures.bob(using: &generator)
        var ready = try MachineFixtures.party(alice, peer: bob, peerDevice: bob.device, pinned: nil, phase: MachineFixtures.readyForEverything, using: &generator)
        let display = SasDisplay(
            agreement: MachineFixtures.agreement(mac: .v2), theirKey: try Curve25519PrivateKey.generate(using: &generator).publicKey,
            codes: SasCodes(emoji: nil, decimals: nil), earlyMac: nil)
        var comparing = try MachineFixtures.party(alice, peer: bob, peerDevice: bob.device, pinned: nil, phase: .sasComparing(display), using: &generator)

        // Act
        let cancelled = ready.apply(.action(.cancel))
        let rejected = comparing.apply(.action(.rejectSas))

        // Assert
        #expect(cancelled.phase == .done(.cancelled(by: .local(.user), code: .user)))
        #expect(cancelled.cancelCodes == [.user])
        #expect(rejected.phase == .done(.cancelled(by: .local(.codesDiffer), code: .mismatchedSas)))
        #expect(rejected.cancelCodes == [.mismatchedSas])
    }

    /// The same device asking again cancels an open attempt with `m.unexpected_message` and the cause
    /// `repeatedAttempt`; an attempt whose keys are already verified keeps going.
    @Test func repeatedAttemptCancelsAnOpenFlowButNotAVerifiedOne() throws {
        // Arrange
        var generator = SplitMix64(seed: 42)
        let alice = try MachineFixtures.alice(using: &generator)
        let bob = try MachineFixtures.bob(using: &generator)
        var open = try MachineFixtures.party(alice, peer: bob, role: .responder, peerDevice: bob.device, pinned: nil, phase: MachineFixtures.readyForEverything, using: &generator)
        let signing = VerificationPhase.confirmingSignatures(
            PendingSignatures(subjects: VerifiedSubjects(user: bob.user, device: nil, masterKey: bob.master.publicKey), pending: [.peerMaster], next: .finish))
        var verified = try MachineFixtures.party(alice, peer: bob, role: .responder, peerDevice: bob.device, pinned: nil, phase: signing, using: &generator)

        // Act
        let cancelled = open.apply(.repeatedAttempt)
        let kept = verified.apply(.repeatedAttempt)

        // Assert
        #expect(cancelled.phase == .done(.cancelled(by: .local(.repeatedAttempt), code: .unexpectedMessage)))
        #expect(cancelled.effects == [.send(.cancel(VerificationCancel(code: .unexpectedMessage, reason: "Unexpected verification message")), to: .peer)])
        #expect(kept.disposition == .ignored(.notApplicable))
        #expect(verified.state.phase == signing)
    }

    /// A placeholder holding a peer's event for this device's unrecorded in-room request sends nothing when cancelled
    /// or when its deadline passes: the request it waits for may be someone else's.
    @Test func placeholderCancelOrExpirySendsNothing() throws {
        // Arrange
        var generator = SplitMix64(seed: 43)
        let alice = try MachineFixtures.alice(using: &generator)
        let bob = try MachineFixtures.bob(using: &generator)
        let placeholder = VerificationPhase.requested(
            RequestInfo(ourMethods: [], theirMethods: [], targets: [], origin: .awaitingOwnRequest, buffered: []))
        let room = FlowTransport.inRoom(try RoomId("!dm:fabric.test"))
        var cancelledParty = try MachineFixtures.party(alice, peer: bob, transport: room, peerDevice: nil, pinned: nil, phase: placeholder, using: &generator)
        var expiredParty = try MachineFixtures.party(alice, peer: bob, transport: room, peerDevice: nil, pinned: nil, phase: placeholder, using: &generator)

        // Act
        let cancelled = cancelledParty.apply(.action(.cancel))
        let expired = expiredParty.apply(.deadlinePassed)

        // Assert
        #expect(cancelled.phase == .done(.cancelled(by: .local(.user), code: .user)))
        #expect(cancelled.effects.isEmpty)
        #expect(expired.phase == .done(.timedOut))
        #expect(expired.effects.isEmpty)
    }
}
