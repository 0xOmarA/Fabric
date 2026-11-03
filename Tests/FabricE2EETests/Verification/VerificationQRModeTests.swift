import FabricCore
import FabricCrypto
import FabricE2EE
import FabricProtocol
import Testing

/// QR verification between a user's own devices (spec "QR codes", modes 0x01 and 0x02) and the two mismatches the spec
/// names: a scanned code that is not the other device's ("the code is incorrect") and a reciprocate with another secret
/// ("an attack was attempted"). Each mode verifies only what its code vouches for: the device that trusts the master
/// key signs the other device, the new device learns the master key and asks for the secrets. Weaker oracle: both
/// sides are Fabric's machine, and the codes of the mismatch cases are built byte by byte from the spec.
struct VerificationQRModeTests {
    /// The trusted device shows mode 0x01 (the master key, then the new device's key) and the new device scans it:
    /// the new device marks the master key verified and asks for the secrets; the trusted device, once the scan is
    /// confirmed, signs the new device and marks no master key.
    @Test func qrMode01OwnDeviceTrustingMasterVerifiesBothWays() throws {
        // Arrange
        var generator = SplitMix(seed: 30)
        let devices = try OwnDeviceFixtures.devices(using: &generator)
        var pair = try OwnDeviceFixtures.readyPair(devices, using: &generator)
        let code = try #require(Self.shownCode(pair.trusted))

        // Act
        let scanned = pair.new.apply(.action(.scanQR(code.encoded)))
        for message in pair.trusted.outgoingFrom(pair.new, scanned) {
            _ = pair.trusted.apply(.message(message))
        }
        let confirmed = pair.trusted.apply(.action(.confirmQRScanned))

        // Assert
        let master = devices.trusted.master.publicKey
        #expect(code.mode == .selfVerifyingTrustedMaster)
        #expect(scanned.effects.contains(.verifyOwnMaster(Ed25519Key(bytes: master.bytes))))
        #expect(scanned.effects.contains(.requestSecrets([.crossSigningMaster, .crossSigningSelfSigning, .crossSigningUserSigning], from: devices.trusted.device)))
        #expect(Self.subjects(scanned.phase) == VerifiedSubjects(user: devices.new.user, device: nil, masterKey: master))
        #expect(confirmed.effects.contains(.uploadSignatures([.peerDevice])))
        #expect(!confirmed.effects.contains { if case .verifyOwnMaster = $0 { true } else { false } })
        #expect(Self.subjects(confirmed.phase) == VerifiedSubjects(user: devices.new.user, device: devices.new.device, masterKey: nil))
    }

    /// The new device shows mode 0x02 (its own key, then the master key as published) and the trusted device scans
    /// it: the trusted device signs the new device; the new device, once the scan is confirmed, marks the master key
    /// verified and asks for the secrets.
    @Test func qrMode02OwnDeviceNotTrustingMasterVerifiesBothWays() throws {
        // Arrange
        var generator = SplitMix(seed: 31)
        let devices = try OwnDeviceFixtures.devices(using: &generator)
        var pair = try OwnDeviceFixtures.readyPair(devices, using: &generator)
        let code = try #require(Self.shownCode(pair.new))

        // Act
        let scanned = pair.trusted.apply(.action(.scanQR(code.encoded)))
        for message in pair.new.outgoingFrom(pair.trusted, scanned) {
            _ = pair.new.apply(.message(message))
        }
        let confirmed = pair.new.apply(.action(.confirmQRScanned))

        // Assert
        let master = devices.trusted.master.publicKey
        #expect(code.mode == .selfVerifyingUntrustedMaster)
        #expect(scanned.effects.contains(.uploadSignatures([.peerDevice])))
        #expect(!scanned.effects.contains { if case .verifyOwnMaster = $0 { true } else { false } })
        #expect(Self.subjects(scanned.phase) == VerifiedSubjects(user: devices.new.user, device: devices.new.device, masterKey: nil))
        #expect(confirmed.effects.contains(.verifyOwnMaster(Ed25519Key(bytes: master.bytes))))
        #expect(confirmed.effects.contains(.requestSecrets([.crossSigningMaster, .crossSigningSelfSigning, .crossSigningUserSigning], from: devices.trusted.device)))
        #expect(Self.subjects(confirmed.phase) == VerifiedSubjects(user: devices.new.user, device: nil, masterKey: master))
    }

    /// The new device scans the trusted device's mode 0x01 code before it has read the server's backup version: it asks
    /// for the backup key with the cross-signing keys, since the verified device answers only this flow, but waits only
    /// for the cross-signing keys, since there may be no backup (EI 1.24 step 2, 1.27). Once those arrived and its own
    /// signature is confirmed, the flow ends verified without the backup key.
    @Test func newDeviceBeforeItsBackupVersionReadAsksForTheBackupKeyWithoutWaitingForIt() throws {
        // Arrange
        var generator = SplitMix(seed: 32)
        let devices = try OwnDeviceFixtures.devices(using: &generator)
        var pair = try OwnDeviceFixtures.readyPair(devices, newDeviceBackup: .notYetRead, using: &generator)
        let code = try #require(Self.shownCode(pair.trusted))

        // Act
        let scanned = pair.new.apply(.action(.scanQR(code.encoded)))
        let secrets: [SecretName] = [.crossSigningMaster, .crossSigningSelfSigning, .crossSigningUserSigning]
        let stored = secrets.map { pair.new.apply(.secretStored($0)) }
        let signed = pair.new.apply(.signaturesConfirmed([.ownDevice]))

        // Assert
        #expect(scanned.effects.contains(.requestSecrets(secrets + [.megolmBackupV1], from: devices.trusted.device)))
        #expect(Self.awaited(scanned.phase) == secrets)
        #expect(stored.last.flatMap { Self.awaited($0.phase) } == [])
        #expect(signed.phase == .done(.verified(VerifiedSubjects(user: devices.new.user, device: nil, masterKey: devices.trusted.master.publicKey))))
    }

    /// A new device that read the server's version asks for the backup key and waits for it; one that read that the server
    /// has no backup does not ask for it.
    @Test func newDeviceAsksForTheBackupKeyOnlyWhenABackupMayExist() throws {
        // Arrange
        var generator = SplitMix(seed: 33)
        let devices = try OwnDeviceFixtures.devices(using: &generator)
        var known = try OwnDeviceFixtures.readyPair(devices, newDeviceBackup: .versionKnown, using: &generator)
        var absent = try OwnDeviceFixtures.readyPair(devices, newDeviceBackup: .noVersion, using: &generator)
        let knownCode = try #require(Self.shownCode(known.trusted))
        let absentCode = try #require(Self.shownCode(absent.trusted))

        // Act
        let withVersion = known.new.apply(.action(.scanQR(knownCode.encoded)))
        let withoutVersion = absent.new.apply(.action(.scanQR(absentCode.encoded)))

        // Assert
        let secrets: [SecretName] = [.crossSigningMaster, .crossSigningSelfSigning, .crossSigningUserSigning]
        #expect(withVersion.effects.contains(.requestSecrets(secrets + [.megolmBackupV1], from: devices.trusted.device)))
        #expect(Self.awaited(withVersion.phase) == secrets + [.megolmBackupV1])
        #expect(withoutVersion.effects.contains(.requestSecrets(secrets, from: devices.trusted.device)))
        #expect(Self.awaited(withoutVersion.phase) == secrets)
    }

    /// The other side scanned our code but reciprocates with another secret: the flow ends as an attack attempt
    /// (`reciprocateSecretMismatch`), `m.key_mismatch` goes out, and nothing is verified or signed.
    @Test func reciprocateWithWrongSecretEndsAsAttackAttempted() throws {
        // Arrange
        var generator = SplitMix(seed: 32)
        let alice = try MachineFixtures.alice(using: &generator)
        let bobKeys = try MachineFixtures.bob(using: &generator)
        let received = VerificationPhase.requested(
            RequestInfo(
                ourMethods: VerificationMachine.supportedMethods, theirMethods: VerificationMachine.supportedMethods, targets: [],
                origin: .received(requestedAt: 1), buffered: []))
        var bob = try MachineFixtures.party(bobKeys, peer: alice, role: .responder, peerDevice: alice.device, pinned: nil, phase: received, using: &generator)
        _ = bob.apply(.action(.accept))
        let shown = Self.shownCode(bob)
        let wrong = MachineFixtures.message(
            .start(VerificationStart(fromDevice: alice.device, method: .reciprocateV1(secret: Base64.encode(SpecQRPayload.secret)))), from: alice.user,
            flow: bob.identity.id)

        // Act
        let transition = bob.apply(.message(wrong))

        // Assert
        #expect(shown?.mode == .verifyingAnotherUser)
        #expect(transition.phase == .done(.cancelled(by: .local(.reciprocateSecretMismatch), code: .keyMismatch)))
        #expect(transition.cancelCodes == [.keyMismatch])
        #expect(transition.effects.count == 1)
    }

    /// A scanned code that is not the other device's ends as an incorrect code (`scannedCodeIncorrect`) with
    /// `m.key_mismatch`, never as the user's cancel: bytes that are no code, a code of another flow, and a code with the
    /// wrong keys in each mode.
    @Test func scannedCodeWithWrongKeysEndsAsIncorrectCode() throws {
        // Arrange
        var generator = SplitMix(seed: 33)
        let alice = try MachineFixtures.alice(using: &generator)
        let bobKeys = try MachineFixtures.bob(using: &generator)
        let stranger = try Ed25519PrivateKey.generate(using: &generator).publicKey
        let flow = try FlowID("$flow:fabric.test").rawValue
        let bob = try MachineFixtures.party(
            bobKeys, peer: alice, peerDevice: alice.device, pinned: nil, phase: MachineFixtures.readyForEverything, using: &generator)
        let devices = try OwnDeviceFixtures.devices(using: &generator)
        let pair = try OwnDeviceFixtures.readyPair(devices, using: &generator)
        var newDevice = pair.new
        var trustedDevice = pair.trusted
        let master = devices.trusted.master.publicKey
        let userCodes: [[UInt8]] = [
            [0x01, 0x02, 0x03],
            SpecQRPayload.bytes(mode: 0x00, flowId: "$another:fabric.test", first: alice.master.publicKey, second: bobKeys.master.publicKey, secret: SpecQRPayload.secret),
            SpecQRPayload.bytes(mode: 0x00, flowId: flow, first: stranger, second: bobKeys.master.publicKey, secret: SpecQRPayload.secret),
        ]
        let mode01 = SpecQRPayload.bytes(mode: 0x01, flowId: flow, first: master, second: stranger, secret: SpecQRPayload.secret)
        let mode02 = SpecQRPayload.bytes(mode: 0x02, flowId: flow, first: stranger, second: master, secret: SpecQRPayload.secret)

        // Act
        var ends = userCodes.map { code in
            var party = bob
            return party.apply(.action(.scanQR(code)))
        }
        ends.append(newDevice.apply(.action(.scanQR(mode01))))
        ends.append(trustedDevice.apply(.action(.scanQR(mode02))))

        // Assert
        let incorrect = VerificationPhase.done(.cancelled(by: .local(.scannedCodeIncorrect), code: .keyMismatch))
        #expect(ends.map(\.phase) == Array(repeating: incorrect, count: 5))
        #expect(ends.map(\.cancelCodes) == Array(repeating: [.keyMismatch], count: 5))
        #expect(ends.allSatisfy { $0.effects.count == 1 })
    }

    /// The code a party in `ready` shows.
    private static func shownCode(_ party: MachineParty) -> VerificationQRCode? {
        guard case .ready(let ready) = party.state.phase else {
            return nil
        }
        return ready.shownCode
    }

    /// The secrets a flow waiting for secrets still waits for, in the order asked.
    private static func awaited(_ phase: VerificationPhase) -> [SecretName]? {
        guard case .awaitingSecrets(let pending) = phase else {
            return nil
        }
        return pending.requested.filter { !pending.received.contains($0) }
    }

    /// What a phase past the checks verified.
    private static func subjects(_ phase: VerificationPhase) -> VerifiedSubjects? {
        switch phase {
        case .confirmingSignatures(let pending): pending.subjects
        case .awaitingSecrets(let pending): pending.subjects
        case .done(.verified(let subjects)): subjects
        case .requested, .ready, .sasNegotiating, .sasComparing, .sasConfirmed, .qrExchanging, .qrHeld, .done: nil
        }
    }
}
