import FabricCore
import FabricCrypto
import FabricE2EE
import FabricProtocol
import FabricTestTime
import FabricWork
import Testing

/// QR steps held for the peer device's keys (EI 1.24, C70): the scan of the other device's code, or the other device's
/// `m.reciprocate.v1` for ours, fixes that device's keys as `/keys/query` lists them, so while the store does not list
/// the device and a query of its user's list is due the step waits for that answer. One user's two devices after a new
/// login: the device that trusts the master key scans the new device's mode 0x02 code while its own list is due, and the
/// new device receives the reciprocate while its list is due. An answer listing the device lets the step go on; one
/// without it fails the flow as an unknown device; one overtaken by another change keeps it held. The code the trusted
/// device shows carries the new device's key, so it is built only once a list holds that key. Weaker oracle: Fabric's
/// own machine on both sides; the snapshots each device holds are set by the test as the answers would leave them.
struct VerificationQRHoldTests {
    /// The trusted device accepts the new device's request while its own list is due without the new device: its ready
    /// shows no code, never mode 0x02, which would say it does not trust the master key. An answer still without the new
    /// device changes nothing. The answer listing the new device builds mode 0x01 (the master key, then the new device's
    /// key as listed), sending nothing and keeping the deadline, and the new device's scan of that code verifies the
    /// master key and asks the trusted device for the secrets.
    @Test func theTrustedDevicesCodeIsBuiltOnlyOnceAnAnswerListsTheNewDevice() throws {
        // Arrange
        var generator = SplitMix64(seed: 55)
        let devices = try OwnDeviceFixtures.devices(using: &generator)
        var new = try OwnDeviceFixtures.newParty(devices, phase: MachineFixtures.sentRequest(to: [devices.trusted.device]), using: &generator)
        let received = VerificationPhase.requested(
            RequestInfo(
                ourMethods: VerificationMachine.supportedMethods, theirMethods: VerificationMachine.supportedMethods, targets: [],
                origin: .received(requestedAt: 1), buffered: []))
        var trusted = try OwnDeviceFixtures.trustedParty(devices, phase: received, using: &generator)
        let listed = trusted.peer
        trusted.peer = Self.without(devices.new.device, listed, listing: .queryDue)

        // Act
        let accepted = trusted.apply(.action(.accept))
        for message in new.outgoingFrom(trusted, accepted) {
            _ = new.apply(.message(message))
        }
        trusted.peer = Self.without(devices.new.device, listed, listing: .answered)
        let withoutTheDevice = trusted.apply(.deviceListAnswered)
        trusted.peer = listed
        let answered = trusted.apply(.deviceListAnswered)
        let code = try #require(Self.shownCode(trusted))
        let scanned = new.apply(.action(.scanQR(code.encoded)))

        // Assert
        let master = devices.trusted.master.publicKey
        guard case .ready(let ready) = accepted.phase else {
            Issue.record("the accepted request must be ready, not \(accepted.phase)")
            return
        }
        #expect(ready.shownCode == nil)
        #expect(new.outgoingFrom(trusted, accepted).map(\.body.type) == [.ready])
        #expect(withoutTheDevice.disposition == .ignored(.notApplicable))
        #expect(withoutTheDevice.phase == accepted.phase)
        #expect(answered.disposition == .applied)
        #expect(answered.progress == .unchanged)
        #expect(answered.effects.isEmpty)
        #expect(answered.fixedPeer == nil)
        #expect(code.mode == .selfVerifyingTrustedMaster)
        #expect(code.firstKey == QRCodeKey(master))
        #expect(code.secondKey == QRCodeKey(devices.new.deviceKey.publicKey))
        #expect(scanned.effects.contains(.verifyOwnMaster(Ed25519Key(bytes: master.bytes))))
        #expect(scanned.effects.contains(.requestSecrets([.crossSigningMaster, .crossSigningSelfSigning, .crossSigningUserSigning], from: devices.trusted.device)))
    }

    /// The trusted device scans the new device's code while its own list is due without the new device: the scan is
    /// held, nothing is sent and no key is fixed. Once the answer lists the new device, the code's keys match the stored
    /// ones: the reciprocate start and `done` go out, the trusted device signs the new device, and the new device's keys
    /// are the ones fixed.
    @Test func aHeldScanIsCheckedAndReciprocatedOnceTheAnswerListsTheShowingDevice() throws {
        // Arrange
        var generator = SplitMix64(seed: 50)
        let devices = try OwnDeviceFixtures.devices(using: &generator)
        var pair = try OwnDeviceFixtures.readyPair(devices, using: &generator)
        let code = try #require(Self.shownCode(pair.new))
        let listed = pair.trusted.peer
        pair.trusted.peer = Self.without(devices.new.device, listed, listing: .queryDue)

        // Act
        let scanned = pair.trusted.apply(.action(.scanQR(code.encoded)))
        pair.trusted.peer = listed
        let answered = pair.trusted.apply(.deviceListAnswered)

        // Assert
        #expect(scanned.disposition == .applied)
        #expect(scanned.phase == .qrHeld(.scan(code)))
        #expect(scanned.effects.isEmpty)
        #expect(scanned.fixedPeer == nil)
        #expect(Self.sentStarts(answered) == [.reciprocateV1(secret: code.sharedSecret.base64)])
        #expect(answered.effects.contains(.send(.done, to: .peer)))
        #expect(answered.effects.contains(.uploadSignatures([.peerDevice])))
        #expect(answered.fixedPeer?.keys?.deviceKey == devices.new.deviceKey.publicKey)
        #expect(Self.subjects(answered.phase) == VerifiedSubjects(user: devices.new.user, device: devices.new.device, masterKey: nil))
    }

    /// The new device receives the trusted device's reciprocate for its code while its list is due without the trusted
    /// device: the reciprocate is held and the user is not asked yet. Once the answer lists the trusted device the user
    /// is asked to confirm the scan, with that device's keys fixed, and confirming marks the master key verified and asks
    /// the trusted device for the secrets.
    @Test func aHeldReciprocateAsksTheUserOnceTheAnswerListsTheScanningDevice() throws {
        // Arrange
        var generator = SplitMix64(seed: 51)
        let devices = try OwnDeviceFixtures.devices(using: &generator)
        var pair = try OwnDeviceFixtures.readyPair(devices, using: &generator)
        let code = try #require(Self.shownCode(pair.new))
        let listed = pair.new.peer
        pair.new.peer = Self.without(devices.trusted.device, listed, listing: .queryDue)
        let messages = pair.new.outgoingFrom(pair.trusted, pair.trusted.apply(.action(.scanQR(code.encoded))))
        let reciprocate = try #require(messages.first)

        // Act
        let received = pair.new.apply(.message(reciprocate))
        pair.new.peer = listed
        let answered = pair.new.apply(.deviceListAnswered)
        let confirmed = pair.new.apply(.action(.confirmQRScanned))

        // Assert
        let master = devices.trusted.master.publicKey
        #expect(received.phase == .qrHeld(.reciprocate(QRExchange(shownCode: code))))
        #expect(received.effects.isEmpty)
        #expect(received.fixedPeer == nil)
        #expect(answered.phase == .qrExchanging(QRExchange(shownCode: code)))
        #expect(answered.effects.isEmpty)
        #expect(answered.fixedPeer?.keys?.deviceKey == devices.trusted.deviceKey.publicKey)
        #expect(confirmed.effects.contains(.verifyOwnMaster(Ed25519Key(bytes: master.bytes))))
        #expect(confirmed.effects.contains(.requestSecrets([.crossSigningMaster, .crossSigningSelfSigning, .crossSigningUserSigning], from: devices.trusted.device)))
    }

    /// The answer the held scan and the held reciprocate wait for does not list the other device: there is nothing left
    /// to wait for, so each flow fails as an unknown device and tells the other device `m.key_mismatch`.
    @Test func heldQRStepsFailWhenTheAnswerDoesNotListTheOtherDevice() throws {
        // Arrange
        var generator = SplitMix64(seed: 52)
        let devices = try OwnDeviceFixtures.devices(using: &generator)
        var scanning = try Self.heldScan(devices, using: &generator)
        var shown = try Self.heldReciprocate(devices, using: &generator)
        scanning.peer = Self.without(devices.new.device, scanning.peer, listing: .answered)
        shown.peer = Self.without(devices.trusted.device, shown.peer, listing: .answered)

        // Act
        let ends = [scanning.apply(.deviceListAnswered), shown.apply(.deviceListAnswered)]

        // Assert
        #expect(ends.map(\.phase) == [.done(.failed(.peerDeviceUnknown)), .done(.failed(.peerDeviceUnknown))])
        #expect(ends.map(\.cancelCodes) == [[.keyMismatch], [.keyMismatch]])
        #expect(ends.map(\.effects.count) == [1, 1])
    }

    /// The other device's list changed again while the answered query was in flight, so another query is due and the
    /// answer still does not list the device: the held scan and the held reciprocate stay held and send nothing.
    @Test func heldQRStepsStayHeldWhileAnotherQueryIsDue() throws {
        // Arrange
        var generator = SplitMix64(seed: 53)
        let devices = try OwnDeviceFixtures.devices(using: &generator)
        var scanning = try Self.heldScan(devices, using: &generator)
        var shown = try Self.heldReciprocate(devices, using: &generator)
        let held = [scanning.state.phase, shown.state.phase]

        // Act
        let answers = [scanning.apply(.deviceListAnswered), shown.apply(.deviceListAnswered)]

        // Assert
        #expect(answers.map(\.disposition) == [.ignored(.notApplicable), .ignored(.notApplicable)])
        #expect(answers.map(\.phase) == held)
        #expect(answers.allSatisfy { $0.effects.isEmpty && $0.fixedPeer == nil })
    }

    /// A held QR step ends as any open flow does: the user's cancel sends `m.user`, the other device's cancel ends it,
    /// the deadline sends `m.timeout`, an in-room event that failed for good fails it without a word, the same device
    /// asking again cancels it with `m.unexpected_message`, and another verification message is unexpected.
    @Test func aHeldQRStepEndsAsAnOpenFlowDoes() throws {
        // Arrange
        var generator = SplitMix64(seed: 54)
        let devices = try OwnDeviceFixtures.devices(using: &generator)
        let scanning = try Self.heldScan(devices, using: &generator)
        let shown = try Self.heldReciprocate(devices, using: &generator)
        let reason = TerminalReason.rejected(try ErrorCode("M_FORBIDDEN"))
        let peerCancel = MachineFixtures.message(
            .cancel(VerificationCancel(code: .user, reason: "no")), from: devices.new.user, flow: scanning.identity.id)
        let parties = [(scanning, devices.new.device), (shown, devices.trusted.device)]

        // Act
        let ends = parties.map { party, other in
            let start = MachineFixtures.message(
                .start(VerificationStart(fromDevice: other, method: .sasV1(VerificationMachine.offer))), from: devices.new.user, flow: party.identity.id)
            let inputs: [VerificationInput] = [.action(.cancel), .message(peerCancel), .deadlinePassed, .sendFailed(reason), .repeatedAttempt, .message(start)]
            return inputs.map { input in
                var copy = party
                return copy.apply(input)
            }
        }

        // Assert
        let expected: [VerificationPhase] = [
            .done(.cancelled(by: .local(.user), code: .user)), .done(.cancelled(by: .peer, code: .user)), .done(.timedOut),
            .done(.failed(.notSent(reason))), .done(.cancelled(by: .local(.repeatedAttempt), code: .unexpectedMessage)),
            .done(.cancelled(by: .local(.protocolViolation), code: .unexpectedMessage)),
        ]
        let codes: [[VerificationCancelCode]] = [[.user], [], [.timeout], [], [.unexpectedMessage], [.unexpectedMessage]]
        for end in ends {
            #expect(end.map(\.phase) == expected)
            #expect(end.map(\.cancelCodes) == codes)
        }
    }

    /// The trusted device after scanning the new device's code while its own list was due without the new device.
    private static func heldScan(_ devices: OwnDeviceFixtures.Devices, using generator: inout SplitMix64) throws -> MachineParty {
        var pair = try OwnDeviceFixtures.readyPair(devices, using: &generator)
        let code = try #require(shownCode(pair.new))
        pair.trusted.peer = without(devices.new.device, pair.trusted.peer, listing: .queryDue)
        _ = pair.trusted.apply(.action(.scanQR(code.encoded)))
        try #require(pair.trusted.state.phase == .qrHeld(.scan(code)))
        return pair.trusted
    }

    /// The new device after receiving the trusted device's reciprocate for its code while its list was due without the
    /// trusted device.
    private static func heldReciprocate(_ devices: OwnDeviceFixtures.Devices, using generator: inout SplitMix64) throws -> MachineParty {
        var pair = try OwnDeviceFixtures.readyPair(devices, using: &generator)
        let code = try #require(shownCode(pair.new))
        pair.new.peer = without(devices.trusted.device, pair.new.peer, listing: .queryDue)
        let reciprocate = try #require(pair.new.outgoingFrom(pair.trusted, pair.trusted.apply(.action(.scanQR(code.encoded)))).first)
        _ = pair.new.apply(.message(reciprocate))
        try #require(pair.new.state.phase == .qrHeld(.reciprocate(QRExchange(shownCode: code))))
        return pair.new
    }

    /// `snapshot` without `device`, its list `listing`.
    private static func without(_ device: DeviceId, _ snapshot: PeerSnapshot, listing: PeerListing) -> PeerSnapshot {
        PeerSnapshot(
            devices: snapshot.devices.filter { $0.key != device }, masterKey: snapshot.masterKey, crossSigningKeys: snapshot.crossSigningKeys,
            listing: listing)
    }

    /// The code a party in `ready` shows.
    private static func shownCode(_ party: MachineParty) -> VerificationQRCode? {
        guard case .ready(let ready) = party.state.phase else {
            return nil
        }
        return ready.shownCode
    }

    /// The methods of every start a transition sends.
    private static func sentStarts(_ transition: VerificationTransition) -> [StartMethod] {
        transition.effects.compactMap { effect in
            guard case .send(.start(let start), _) = effect else {
                return nil
            }
            return start.method
        }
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
