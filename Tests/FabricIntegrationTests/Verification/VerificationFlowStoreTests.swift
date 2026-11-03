import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The persisted form of verification flows (EI 1.5 `verification_flow`): every phase, with the flow's sealed
/// ephemeral key, survives a write and a read in another transaction, as it must across a handover; the codes
/// of a SAS on screen are derived again from the sealed key and come back equal. Weaker oracle: Fabric's own
/// store, no counterpart reads it.
@Suite(.scratchDirectory)
struct VerificationFlowStoreTests {
    /// One flow per phase (every local cancel cause among the ends) is written and read back unchanged, with its
    /// identity, fixed keys, start and deadline; the due-deadline query names exactly the open flows past the instant.
    @Test func everyPhaseRoundTripsThroughTheStore() async throws {
        // Arrange
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let store = try await E2EEStore.create(account: account)
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEV"), account: account)
        let bob = try UserId("@bob:fabric.test")
        let bobDevice = try DeviceId("BOBDEV")
        let pinned = PinnedKeys(device: bobDevice, deviceKey: try Ed25519PrivateKey.generate().publicKey, masterKey: try Ed25519PrivateKey.generate().publicKey)
        let secrets = try FlowSecrets.generate()
        let theirKey = try Curve25519PrivateKey.generate().publicKey
        let agreement = SasAgreement(
            side: .starter(commitment: "commitment"), keyAgreement: .curve25519HkdfSha256, mac: .legacy, shortCodes: [.decimal, .emoji],
            canonicalStart: Array("{}".utf8))
        let accepted = SasAgreement(side: .accepter, keyAgreement: .curve25519HkdfSha256, mac: .v2, shortCodes: [.emoji], canonicalStart: [9])
        let identity = FlowIdentity(id: try FlowID("flow-7"), transport: .toDevice, role: .initiator, peerUser: bob, peerDevice: bobDevice, pinned: pinned)
        let codes = try #require(
            VerificationMachine.codes(agreement: agreement, theirKey: theirKey, identity: identity, ownUser: own.user, ownDevice: own.device, secrets: secrets))
        let subjects = VerifiedSubjects(user: bob, device: bobDevice, masterKey: pinned.masterKey)
        let code = try VerificationQRCode(
            mode: .verifyingAnotherUser, flowId: "round-trip", firstKey: QRCodeKey(pinned.deviceKey), secondKey: QRCodeKey(pinned.deviceKey),
            sharedSecret: secrets.qrSecret)
        let mac = SasMac(mac: KeyMap(entries: [KeyMapEntry(id: try KeyID(parsing: "ed25519:BOBDEV"), value: "bWFj")]), keys: "a2V5cw")
        let message = PeerMessage(
            sender: bob, device: bobDevice, body: .ready(VerificationReady(fromDevice: bobDevice, methods: [.sasV1])),
            canonicalContent: try CanonicalJSON.encode(
                VerificationContent(route: .toDevice(transactionId: "round-trip"), body: .ready(VerificationReady(fromDevice: bobDevice, methods: [.sasV1])))
                    .jsonValue()))
        let phases: [VerificationPhase] = [
            .requested(RequestInfo(ourMethods: [.sasV1], theirMethods: [.qrCodeShowV1], targets: [bobDevice], origin: .received(requestedAt: 7), buffered: [message])),
            .requested(
                RequestInfo(
                    ourMethods: [.sasV1], theirMethods: [.sasV1], targets: [],
                    origin: .legacyStart(ReceivedStart(fromDevice: bobDevice, offer: VerificationMachine.offer, canonicalContent: [1, 2, 3])), buffered: [])),
            .requested(RequestInfo(ourMethods: [], theirMethods: [], targets: [], origin: .awaitingOwnRequest, buffered: [])),
            .ready(ReadyInfo(ourMethods: VerificationMachine.supportedMethods, theirMethods: [.sasV1], shownCode: code)),
            .sasNegotiating(.startSent(SentStart(offer: VerificationMachine.offer, canonicalContent: [4, 5]))),
            .sasNegotiating(.acceptSent(accepted)), .sasNegotiating(.keySent(agreement)),
            .sasComparing(SasDisplay(agreement: agreement, theirKey: theirKey, codes: codes, earlyMac: mac)),
            .sasConfirmed(SasConfirmation(agreement: agreement, theirKey: theirKey)), .qrExchanging(QRExchange(shownCode: code)),
            .sasNegotiating(.acceptHeld(ReceivedStart(fromDevice: bobDevice, offer: VerificationMachine.offer, canonicalContent: [6, 7]))),
            .sasNegotiating(.startHeld), .qrHeld(.scan(code)), .qrHeld(.reciprocate(QRExchange(shownCode: code))),
            .confirmingSignatures(PendingSignatures(subjects: subjects, pending: [.peerMaster, .peerDevice], next: .requestSecrets)),
            .awaitingSecrets(PendingSecrets(subjects: subjects, requested: [.crossSigningSelfSigning], received: [], selfSignature: .uploading)),
            .done(.verifiedWithoutSecrets(missing: [.crossSigningMaster, .megolmBackupV1])), .done(.cancelled(by: .peer, code: .mismatchedSas)),
            .done(.failed(.signatureRejected(try ErrorCode("M_INVALID_SIGNATURE")))), .done(.timedOut),
        ] + LocalCancelCause.allCases.map { .done(.cancelled(by: .local($0), code: .keyMismatch)) }
        let flows = try phases.enumerated().map { index, phase in
            StoredFlow(
                identity: FlowIdentity(
                    id: try FlowID("flow-\(index)"), transport: .toDevice, role: .initiator, peerUser: bob, peerDevice: bobDevice, pinned: pinned),
                state: VerificationFlowState(phase: phase, seen: [MessageDigest(message)]), startedAt: ServerInstant(milliseconds: Int64(500 + index)),
                expiresAt: ServerInstant(milliseconds: Int64(1_000 + index)), secrets: secrets)
        }
        try await store.write { txn throws(StoreFailure) in
            for flow in flows {
                try VerificationFlowStore.save(flow, own: own.user, in: &txn)
            }
        }

        // Act
        let read = try await store.read { txn throws(StoreFailure) in
            try flows.map { flow throws(StoreFailure) -> StoredFlow? in
                guard case .found(let stored) = try VerificationFlowStore.flow(flow.identity.id, own: own, in: txn) else {
                    return nil
                }
                return stored
            }
        }
        let due = try await store.read { txn throws(StoreFailure) in try VerificationFlowStore.due(at: ServerInstant(milliseconds: 1_003), in: txn) }

        // Assert
        for (index, flow) in flows.enumerated() {
            #expect(read[index]?.state.phase == flow.state.phase, "phase \(index)")
        }
        #expect(read.map { $0?.state.seen } == flows.map(\.state.seen))
        #expect(read.map { $0?.identity } == flows.map(\.identity))
        #expect(read.map { $0?.expiresAt } == flows.map(\.expiresAt))
        #expect(read.map { $0?.startedAt } == flows.map(\.startedAt))
        #expect(read.map { $0?.secrets.ephemeral.publicKey } == flows.map(\.secrets.ephemeral.publicKey))
        #expect(due.map(\.rawValue) == ["flow-0", "flow-1", "flow-2", "flow-3"])
    }
}
