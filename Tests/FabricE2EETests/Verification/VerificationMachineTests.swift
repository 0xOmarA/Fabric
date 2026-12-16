import FabricCore
import FabricCrypto
import FabricE2EE
import FabricProtocol
import FabricTestTime
import Testing

/// The transition table of EI 1.24 (verification report mode 4, spec S9), checked on the pure machine: event
/// orders and duplicates as a property over seeded schedules, and the rows one side decides alone. Weaker oracle
/// for the protocol flow: both sides are Fabric's machine here; the counterparts check the same paths in the
/// integration and interop suites (vodozemac SAS driver, nio).
struct VerificationMachineTests {
    /// 300 seeded schedules of a full SAS verification between two users: the two directions interleave freely,
    /// any delivered event may arrive again at any time, either side or both start SAS. Every schedule ends with
    /// both sides verified on each other's fixed keys, with equal codes, no cancellation, and no duplicate that
    /// changed a phase or produced an effect.
    @Test func verificationTransitionTableAllPermutations() throws {
        // Arrange
        let seeds = UInt64(0)..<UInt64(300)

        // Act
        var failures: [UInt64] = []
        var duplicates = 0
        var simultaneous = 0
        for seed in seeds {
            var generator = SplitMix64(seed: seed)
            let starter = FlowSimulation.Starter.allCases[Int(seed % 3)]
            var simulation = try FlowSimulation(starter: starter, using: &generator)
            let outcome = simulation.run(using: &generator)
            duplicates += outcome.duplicatesDelivered
            simultaneous += starter == .both ? 1 : 0
            let verified =
                outcome.alice == .done(.verified(outcome.bobKeys)) && outcome.bob == .done(.verified(outcome.aliceKeys))
                && outcome.aliceCodes != nil && outcome.aliceCodes == outcome.bobCodes && outcome.cancellations == 0
                && outcome.duplicatesThatChangedState == 0
            if !verified {
                failures.append(seed)
            }
        }

        // Assert
        #expect(failures.isEmpty)
        #expect(duplicates > 300)
        #expect(simultaneous == 100)
    }

    /// One own device of a to-device fan-out answers with `ready`: the flow fixes that device and the other
    /// devices asked get `m.accepted`.
    @Test func fanOutReadyCancelsTheOtherDevicesWithAccepted() throws {
        // Arrange
        var generator = SplitMix64(seed: 1)
        let alice = try MachineFixtures.alice(using: &generator)
        let other = try DeviceId("OTHERDEV")
        let second = try DeviceId("SECONDDEV")
        let peer = PartyKeys(user: alice.user, device: other, deviceKey: alice.deviceKey, master: alice.master)
        var party = try MachineFixtures.party(
            alice, peer: peer, peerDevices: [other: alice.deviceKey.publicKey, second: alice.deviceKey.publicKey], peerDevice: nil, pinned: nil,
            phase: MachineFixtures.sentRequest(to: [other, second]), using: &generator)
        let ready = MachineFixtures.message(
            .ready(VerificationReady(fromDevice: other, methods: [.sasV1])), from: alice.user, flow: party.identity.id)

        // Act
        let transition = party.apply(.message(ready))

        // Assert
        #expect(transition.cancelCodes == [.accepted])
        #expect(transition.effects.first == .send(.cancel(VerificationCancel(code: .accepted, reason: "Accepted on another device")), to: .devices([second])))
        #expect(transition.fixedPeer?.device == other)
        #expect(party.identity.peerDevice == other)
    }

    /// The peer declines a fan-out request: the flow ends cancelled by the peer and every device asked gets
    /// `m.user`.
    @Test func declinedFanOutEndsCancelledAndTellsEveryDeviceAsked() throws {
        // Arrange
        var generator = SplitMix64(seed: 2)
        let alice = try MachineFixtures.alice(using: &generator)
        let bob = try MachineFixtures.bob(using: &generator)
        var party = try MachineFixtures.party(
            alice, peer: bob, peerDevice: nil, pinned: nil, phase: MachineFixtures.sentRequest(to: [bob.device]), using: &generator)
        let decline = MachineFixtures.message(.cancel(VerificationCancel(code: .user)), from: bob.user, flow: party.identity.id)

        // Act
        let transition = party.apply(.message(decline))

        // Assert
        #expect(transition.phase == .done(.cancelled(by: .peer, code: .user)))
        #expect(transition.cancelCodes == [.user])
    }

    /// Both devices start, with different methods: the flow is cancelled with `m.unexpected_message`.
    @Test func startsWithDifferentMethodsCancelUnexpectedMessage() throws {
        // Arrange
        var generator = SplitMix64(seed: 3)
        let alice = try MachineFixtures.alice(using: &generator)
        let bob = try MachineFixtures.bob(using: &generator)
        var party = try MachineFixtures.party(
            alice, peer: bob, peerDevice: bob.device, pinned: nil, phase: MachineFixtures.readyForEverything, using: &generator)
        _ = party.apply(.action(.startSas))
        let reciprocate = MachineFixtures.message(
            .start(VerificationStart(fromDevice: bob.device, method: .reciprocateV1(secret: "c2VjcmV0c2VjcmV0"))), from: bob.user, flow: party.identity.id)

        // Act
        let transition = party.apply(.message(reciprocate))

        // Assert
        #expect(transition.phase == .done(.cancelled(by: .local(.protocolViolation), code: .unexpectedMessage)))
        #expect(transition.cancelCodes == [.unexpectedMessage])
    }

    /// A flow without progress for 10 minutes ends timed out and tells the peer `m.timeout`.
    @Test func deadlineInReadyTimesOutAndSendsTimeout() throws {
        // Arrange
        var generator = SplitMix64(seed: 4)
        let alice = try MachineFixtures.alice(using: &generator)
        let bob = try MachineFixtures.bob(using: &generator)
        var party = try MachineFixtures.party(
            alice, peer: bob, peerDevice: bob.device, pinned: nil, phase: MachineFixtures.readyForEverything, using: &generator)

        // Act
        let transition = party.apply(.deadlinePassed)

        // Assert
        #expect(transition.phase == .done(.timedOut))
        #expect(transition.cancelCodes == [.timeout])
    }

    /// An in-room event for a request whose event ID this device has not recorded yet is buffered in
    /// `requested`, and sends nothing.
    @Test func inRoomEventBeforeOwnRequestIsBuffered() throws {
        // Arrange
        var generator = SplitMix64(seed: 5)
        let alice = try MachineFixtures.alice(using: &generator)
        let bob = try MachineFixtures.bob(using: &generator)
        let placeholder = VerificationPhase.requested(
            RequestInfo(ourMethods: [], theirMethods: [], targets: [], origin: .awaitingOwnRequest, buffered: []))
        var party = try MachineFixtures.party(
            alice, peer: bob, transport: .inRoom(try RoomId("!dm:fabric.test")), peerDevice: nil, pinned: nil, phase: placeholder, using: &generator)
        let ready = MachineFixtures.message(.ready(VerificationReady(fromDevice: bob.device, methods: [.sasV1])), from: bob.user, flow: party.identity.id)

        // Act
        let transition = party.apply(.message(ready))

        // Assert
        guard case .requested(let request) = transition.phase else {
            Issue.record("the placeholder left requested")
            return
        }
        #expect(request.buffered == [ready])
        #expect(transition.effects.isEmpty)
    }

    /// The peer's MAC names a key outside the keys fixed at the start: `m.key_mismatch`; the same MAC without
    /// that key verifies the device (C70).
    @Test func macNamingKeyOutsideTheFixedSetCancelsKeyMismatch() throws {
        // Arrange
        var generator = SplitMix64(seed: 6)
        let alice = try MachineFixtures.alice(using: &generator)
        let bob = try MachineFixtures.bob(using: &generator)
        let bobEphemeral = try Curve25519PrivateKey.generate(using: &generator)
        let pinned = PinnedKeys(device: bob.device, deviceKey: bob.deviceKey.publicKey, masterKey: bob.master.publicKey)
        let phase = VerificationPhase.sasConfirmed(SasConfirmation(agreement: MachineFixtures.agreement(mac: .v2), theirKey: bobEphemeral.publicKey))
        var crafted = try MachineFixtures.party(alice, peer: bob, peerDevice: bob.device, pinned: pinned, phase: phase, using: &generator)
        var honest = crafted
        let device = MacKey(id: "ed25519:\(bob.device.rawValue)", key: bob.deviceKey.publicKey.base64)
        let extra = MacKey(id: "ed25519:OTHERDEV", key: bob.deviceKey.publicKey.base64)
        let craftedMac = try MachineFixtures.peerMac(keys: [device, extra], method: .hkdfHmacSha256V2, bobEphemeral: bobEphemeral, alice: crafted, bob: bob)
        let honestMac = try MachineFixtures.peerMac(keys: [device], method: .hkdfHmacSha256V2, bobEphemeral: bobEphemeral, alice: honest, bob: bob)

        // Act
        let refused = crafted.apply(.message(MachineFixtures.message(.mac(craftedMac), from: bob.user, flow: crafted.identity.id)))
        let accepted = honest.apply(.message(MachineFixtures.message(.mac(honestMac), from: bob.user, flow: honest.identity.id)))

        // Assert
        #expect(refused.phase == .done(.cancelled(by: .local(.sasMacMismatch), code: .keyMismatch)))
        #expect(refused.cancelCodes == [.keyMismatch])
        #expect(accepted.phase == .done(.verified(VerifiedSubjects(user: bob.user, device: bob.device, masterKey: nil))))
        #expect(accepted.cancelCodes.isEmpty)
    }

    /// Under the legacy MAC name, a peer MAC in libolm's encoding and one in the standard encoding (what nio 0.26
    /// sends) both verify; a MAC over another key does not.
    @Test func legacyMacInEitherEncodingVerifiesAndAnotherKeyDoesNot() throws {
        // Arrange
        var generator = SplitMix64(seed: 7)
        let alice = try MachineFixtures.alice(using: &generator)
        let bob = try MachineFixtures.bob(using: &generator)
        let bobEphemeral = try Curve25519PrivateKey.generate(using: &generator)
        let pinned = PinnedKeys(device: bob.device, deviceKey: bob.deviceKey.publicKey, masterKey: nil)
        let phase = VerificationPhase.sasConfirmed(SasConfirmation(agreement: MachineFixtures.agreement(mac: .legacy), theirKey: bobEphemeral.publicKey))
        var libolm = try MachineFixtures.party(alice, peer: bob, peerDevice: bob.device, pinned: pinned, phase: phase, using: &generator)
        var standard = libolm
        var forged = libolm
        let device = MacKey(id: "ed25519:\(bob.device.rawValue)", key: bob.deviceKey.publicKey.base64)
        let wrong = MacKey(id: "ed25519:\(bob.device.rawValue)", key: alice.deviceKey.publicKey.base64)
        let libolmMac = try MachineFixtures.peerMac(keys: [device], method: .hkdfHmacSha256, bobEphemeral: bobEphemeral, alice: libolm, bob: bob)
        let standardMac = try MachineFixtures.peerMac(keys: [device], method: .hkdfHmacSha256V2, bobEphemeral: bobEphemeral, alice: standard, bob: bob)
        let forgedMac = try MachineFixtures.peerMac(keys: [wrong], method: .hkdfHmacSha256V2, bobEphemeral: bobEphemeral, alice: forged, bob: bob)

        // Act
        let fromLibolm = libolm.apply(.message(MachineFixtures.message(.mac(libolmMac), from: bob.user, flow: libolm.identity.id)))
        let fromNio = standard.apply(.message(MachineFixtures.message(.mac(standardMac), from: bob.user, flow: standard.identity.id)))
        let fromForger = forged.apply(.message(MachineFixtures.message(.mac(forgedMac), from: bob.user, flow: forged.identity.id)))

        // Assert
        let verified = VerificationPhase.done(.verified(VerifiedSubjects(user: bob.user, device: bob.device, masterKey: nil)))
        #expect(fromLibolm.phase == verified)
        #expect(fromNio.phase == verified)
        #expect(fromForger.phase == .done(.cancelled(by: .local(.sasMacMismatch), code: .keyMismatch)))
    }

    /// QR between two users (mode 0x00): bob shows, alice scans and reciprocates, bob confirms the scan; each
    /// side verifies the other's master key and signs it with its user-signing key. A code whose second key is
    /// not alice's master key is refused with `m.key_mismatch`.
    @Test func qrScanAndReciprocationVerifyBothMasterKeys() throws {
        // Arrange
        var generator = SplitMix64(seed: 10)
        let aliceKeys = try MachineFixtures.alice(using: &generator)
        let bobKeys = try MachineFixtures.bob(using: &generator)
        var alice = try MachineFixtures.party(
            aliceKeys, peer: bobKeys, peerDevice: nil, pinned: nil, phase: MachineFixtures.sentRequest(to: [bobKeys.device]), using: &generator)
        let received = VerificationPhase.requested(
            RequestInfo(
                ourMethods: VerificationMachine.supportedMethods, theirMethods: VerificationMachine.supportedMethods, targets: [],
                origin: .received(requestedAt: 1), buffered: []))
        var bob = try MachineFixtures.party(
            bobKeys, peer: aliceKeys, role: .responder, peerDevice: aliceKeys.device, pinned: nil, phase: received, using: &generator)
        let bobReady = bob.apply(.action(.accept))
        _ = alice.apply(.message(try #require(alice.outgoingFrom(bob, bobReady).first)))
        guard case .ready(let bobInfo) = bob.state.phase, let bobCode = bobInfo.shownCode else {
            Issue.record("bob shows no code")
            return
        }
        var forged = alice
        let wrongCode = try VerificationQRCode(
            mode: .verifyingAnotherUser, flowId: alice.identity.id.rawValue, firstKey: bobCode.firstKey, secondKey: QRCodeKey(bobKeys.master.publicKey),
            sharedSecret: bobCode.sharedSecret)

        // Act
        let scanned = alice.apply(.action(.scanQR(bobCode.encoded)))
        for message in alice.outgoing(scanned) {
            _ = bob.apply(.message(message))
        }
        let shownConfirmed = bob.apply(.action(.confirmQRScanned))
        let aliceDone = alice.apply(.signaturesConfirmed([.peerMaster]))
        let bobDone = bob.apply(.signaturesConfirmed([.peerMaster]))
        let refused = forged.apply(.action(.scanQR(wrongCode.encoded)))

        // Assert
        #expect(bobCode.mode == .verifyingAnotherUser)
        #expect(scanned.effects.contains(.uploadSignatures([.peerMaster])))
        #expect(shownConfirmed.effects.contains(.uploadSignatures([.peerMaster])))
        #expect(aliceDone.phase == .done(.verified(VerifiedSubjects(user: bobKeys.user, device: nil, masterKey: bobKeys.master.publicKey))))
        #expect(bobDone.phase == .done(.verified(VerifiedSubjects(user: aliceKeys.user, device: nil, masterKey: aliceKeys.master.publicKey))))
        #expect(refused.cancelCodes == [.keyMismatch])
    }

    /// An action that does not fit the phase changes nothing and sends nothing.
    @Test func actionOutsideItsPhaseIsIgnored() throws {
        // Arrange
        var generator = SplitMix64(seed: 8)
        let alice = try MachineFixtures.alice(using: &generator)
        let bob = try MachineFixtures.bob(using: &generator)
        var party = try MachineFixtures.party(
            alice, peer: bob, peerDevice: nil, pinned: nil, phase: MachineFixtures.sentRequest(to: [bob.device]), using: &generator)

        // Act
        let transition = party.apply(.action(.confirmSas))

        // Assert
        #expect(transition.disposition == .ignored(.notApplicable))
        #expect(transition.effects.isEmpty)
        #expect(party.state.phase == MachineFixtures.sentRequest(to: [bob.device]))
    }

    /// Self-verification without the secrets: the deadline ends it `verifiedWithoutSecrets` naming the missing
    /// secrets, and a retry asks the verified device again without a new SAS (C68), the flow staying ended: an ended
    /// flow never moves again (the owner's log: a retried flow went from done back to waiting for secrets).
    @Test func secretsDeadlineEndsTypedAndRetryAsksAgain() throws {
        // Arrange
        var generator = SplitMix64(seed: 9)
        let alice = try MachineFixtures.alice(using: &generator)
        let other = PartyKeys(user: alice.user, device: try DeviceId("OTHERDEV"), deviceKey: alice.deviceKey, master: alice.master)
        let pinned = PinnedKeys(device: other.device, deviceKey: other.deviceKey.publicKey, masterKey: alice.master.publicKey)
        let requested: [SecretName] = [.crossSigningMaster, .crossSigningSelfSigning, .crossSigningUserSigning]
        let waiting = VerificationPhase.awaitingSecrets(
            PendingSecrets(
                subjects: VerifiedSubjects(user: alice.user, device: other.device, masterKey: alice.master.publicKey), requested: requested,
                received: [.crossSigningMaster], selfSignature: .waitingForKey))
        var party = try MachineFixtures.party(alice, peer: other, peerDevice: other.device, pinned: pinned, phase: waiting, using: &generator)

        // Act
        let timedOut = party.apply(.deadlinePassed)
        let retried = party.apply(.action(.retrySecretTransfer))

        // Assert
        #expect(timedOut.phase == .done(.verifiedWithoutSecrets(missing: [.crossSigningSelfSigning, .crossSigningUserSigning])))
        #expect(retried.effects == [.requestSecrets([.crossSigningSelfSigning, .crossSigningUserSigning], from: other.device)])
        #expect(retried.phase == timedOut.phase)
    }

    /// A new Mac verified by another of its user's devices finishes as soon as its own signature is confirmed and the
    /// three cross-signing keys arrived, whether or not the backup key came: the owner's Element sent the cross-signing
    /// keys and never the backup key, and the box said "Finishing verification…" for 64 seconds more. Without the
    /// backup key it ends `verifiedWithoutSecrets` naming only that key (the sheet then says the recovery key restores
    /// the older messages); with it, `verified`. A secret that comes later is still kept (`SecretReceipt`).
    @Test func selfVerificationFinishesWithoutWaitingForTheBackupKey() throws {
        // Arrange
        var generator = SplitMix64(seed: 11)
        let alice = try MachineFixtures.alice(using: &generator)
        let other = PartyKeys(user: alice.user, device: try DeviceId("OTHERDEV"), deviceKey: alice.deviceKey, master: alice.master)
        let pinned = PinnedKeys(device: other.device, deviceKey: other.deviceKey.publicKey, masterKey: alice.master.publicKey)
        let subjects = VerifiedSubjects(user: alice.user, device: other.device, masterKey: alice.master.publicKey)
        let requested: [SecretName] = [.crossSigningMaster, .crossSigningSelfSigning, .crossSigningUserSigning, .megolmBackupV1]
        let signing = VerificationPhase.awaitingSecrets(
            PendingSecrets(
                subjects: subjects, requested: requested, received: [.crossSigningSelfSigning, .crossSigningUserSigning], selfSignature: .uploading))
        var withoutBackup = try MachineFixtures.party(alice, peer: other, peerDevice: other.device, pinned: pinned, phase: signing, using: &generator)
        var withBackup = try MachineFixtures.party(alice, peer: other, peerDevice: other.device, pinned: pinned, phase: signing, using: &generator)

        // Act
        let signed = withoutBackup.apply(.signaturesConfirmed([.ownDevice]))
        let lastKey = withoutBackup.apply(.secretStored(.crossSigningMaster))
        _ = withBackup.apply(.secretStored(.megolmBackupV1))
        _ = withBackup.apply(.signaturesConfirmed([.ownDevice]))
        let complete = withBackup.apply(.secretStored(.crossSigningMaster))

        // Assert
        guard case .awaitingSecrets = signed.phase else {
            Issue.record("the flow ended before the master key came: \(signed.phase)")
            return
        }
        #expect(lastKey.phase == .done(.verifiedWithoutSecrets(missing: [.megolmBackupV1])))
        #expect(complete.phase == .done(.verified(subjects)))
    }
}
