import FabricCore
import FabricCrypto
import FabricE2EE
import FabricProtocol
import FabricTestTime
import Testing

/// What this device's `ready` offers (spec "Key verification framework" and "QR codes"): showing a code answers a
/// requester that scans, scanning answers one that shows, each with `m.reciprocate.v1` on both sides, so an Element-style
/// requester that only shows a code still gets a ready that scans it; a request offering nothing Fabric runs is neither
/// answered nor cancelled. Weaker oracle: the requester's code is built byte by byte from the spec, not by another client.
struct VerificationNegotiationTests {
    /// A requester offering SAS and showing a code (Element Web) gets a ready with SAS, scanning and reciprocate but
    /// not showing; scanning its code then verifies its master key and answers with its secret.
    @Test func readyToAShowOnlyRequesterAdvertisesScanAndReciprocate() throws {
        // Arrange
        var generator = SplitMix64(seed: 20)
        let alice = try MachineFixtures.alice(using: &generator)
        let bobKeys = try MachineFixtures.bob(using: &generator)
        var bob = try MachineFixtures.party(
            bobKeys, peer: alice, role: .responder, peerDevice: alice.device, pinned: nil,
            phase: Self.received(theirMethods: [.sasV1, .qrCodeShowV1, .reciprocateV1]), using: &generator)
        let aliceCode = SpecQRPayload.bytes(
            mode: 0x00, flowId: bob.identity.id.rawValue, first: alice.master.publicKey, second: bobKeys.master.publicKey, secret: SpecQRPayload.secret)

        // Act
        let ready = bob.apply(.action(.accept))
        let shown = Self.shownCode(bob)
        let scanned = bob.apply(.action(.scanQR(aliceCode)))

        // Assert
        #expect(ready.effects == [.send(.ready(VerificationReady(fromDevice: bobKeys.device, methods: [.sasV1, .qrCodeScanV1, .reciprocateV1])), to: .peer)])
        #expect(shown == nil)
        #expect(scanned.effects.first == .send(.start(VerificationStart(fromDevice: bobKeys.device, method: .reciprocateV1(secret: Base64.encode(SpecQRPayload.secret)))), to: .peer))
        #expect(scanned.effects.contains(.uploadSignatures([.peerMaster])))
        #expect(
            scanned.phase
                == .confirmingSignatures(
                    PendingSignatures(
                        subjects: VerifiedSubjects(user: alice.user, device: nil, masterKey: alice.master.publicKey), pending: [.peerMaster], next: .finish)))
    }

    /// A requester that can only scan gets a ready that shows a code (mode 0x00: this user's master key, then the
    /// requester's as stored) and reciprocates.
    @Test func readyToAScanOnlyRequesterShowsACode() throws {
        // Arrange
        var generator = SplitMix64(seed: 21)
        let alice = try MachineFixtures.alice(using: &generator)
        let bobKeys = try MachineFixtures.bob(using: &generator)
        var bob = try MachineFixtures.party(
            bobKeys, peer: alice, role: .responder, peerDevice: alice.device, pinned: nil,
            phase: Self.received(theirMethods: [.qrCodeScanV1, .reciprocateV1]), using: &generator)

        // Act
        let ready = bob.apply(.action(.accept))
        let shown = Self.shownCode(bob)

        // Assert
        #expect(ready.effects == [.send(.ready(VerificationReady(fromDevice: bobKeys.device, methods: [.qrCodeShowV1, .reciprocateV1])), to: .peer)])
        #expect(shown?.mode == .verifyingAnotherUser)
        #expect(shown?.firstKey == QRCodeKey(bobKeys.master.publicKey))
        #expect(shown?.secondKey == QRCodeKey(alice.master.publicKey))
    }

    /// A requester offering SAS alone gets a ready with SAS alone and no code.
    @Test func readyToASasOnlyRequesterOffersNoQr() throws {
        // Arrange
        var generator = SplitMix64(seed: 22)
        let alice = try MachineFixtures.alice(using: &generator)
        let bobKeys = try MachineFixtures.bob(using: &generator)
        var bob = try MachineFixtures.party(
            bobKeys, peer: alice, role: .responder, peerDevice: alice.device, pinned: nil, phase: Self.received(theirMethods: [.sasV1]),
            using: &generator)

        // Act
        let ready = bob.apply(.action(.accept))
        let shown = Self.shownCode(bob)

        // Assert
        #expect(ready.effects == [.send(.ready(VerificationReady(fromDevice: bobKeys.device, methods: [.sasV1])), to: .peer)])
        #expect(shown == nil)
    }

    /// A request whose methods Fabric runs none of (an unknown method; reciprocate alone; showing without reciprocate)
    /// shares no method, and Accept on it is ignored: nothing is sent, the flow stays requested, nothing cancels it.
    @Test func noCommonMethodIsNeitherCancelledNorAccepted() throws {
        // Arrange
        var generator = SplitMix64(seed: 23)
        let alice = try MachineFixtures.alice(using: &generator)
        let bobKeys = try MachineFixtures.bob(using: &generator)
        let offers: [[VerificationMethod]] = [[.unknown("m.unknown.v1")], [.reciprocateV1], [.qrCodeShowV1]]
        var parties = try offers.map { methods in
            try MachineFixtures.party(
                bobKeys, peer: alice, role: .responder, peerDevice: alice.device, pinned: nil, phase: Self.received(theirMethods: methods),
                using: &generator)
        }
        let sasRequest = RequestInfo(
            ourMethods: VerificationMachine.supportedMethods, theirMethods: [.sasV1], targets: [], origin: .received(requestedAt: 1), buffered: [])

        // Act
        let accepted = parties.indices.map { parties[$0].apply(.action(.accept)) }
        let shared = offers.map { Self.request(theirMethods: $0).sharesAMethod }

        // Assert
        #expect(shared == [false, false, false])
        #expect(sasRequest.sharesAMethod)
        #expect(accepted.map(\.disposition) == Array(repeating: .ignored(.notApplicable), count: 3))
        #expect(accepted.allSatisfy { $0.effects.isEmpty })
        #expect(parties.map(\.state.phase) == offers.map { .requested(Self.request(theirMethods: $0)) })
    }

    /// A request alice sent with `theirMethods`, as bob holds it.
    private static func request(theirMethods: [VerificationMethod]) -> RequestInfo {
        RequestInfo(
            ourMethods: VerificationMachine.supportedMethods, theirMethods: theirMethods, targets: [], origin: .received(requestedAt: 1), buffered: [])
    }

    /// The requested phase of that request.
    private static func received(theirMethods: [VerificationMethod]) -> VerificationPhase {
        .requested(request(theirMethods: theirMethods))
    }

    /// The code a party in `ready` shows.
    private static func shownCode(_ party: MachineParty) -> VerificationQRCode? {
        guard case .ready(let ready) = party.state.phase else {
            return nil
        }
        return ready.shownCode
    }
}
