import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// When verification prompts and flows end (spec "Key verification framework"; EI 1.24, S9): an unanswered request's
/// prompt at the earlier of its timestamp plus 10 minutes and its receipt plus 2 minutes, with nothing sent; a flow 10
/// minutes after the last progress or 10 minutes after it began, whichever comes first, with `m.timeout`; a placeholder
/// for this device's own unrecorded request is deleted. Time is the homeserver clock the test sets, and the deadline
/// pass is `expireDue`, the call the owner's timer makes. Weaker oracle: the peer's events are written from the spec.
@Suite(.scratchDirectory)
struct VerificationDeadlineRulesTests {
    /// A request received the moment it was sent waits 2 minutes: its prompt deadline is the receipt plus 120 s, a pass
    /// a millisecond earlier ends nothing, and at the deadline the flow times out without sending anything.
    @Test func freshRequestPromptEndsTwoMinutesAfterReceipt() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        let start = VerificationBench.start
        try await bench.receive(.request, VerificationBench.request("t1", timestamp: start))

        // Act
        let deadline = try await bench.requestedFlows().first?.expiresAt
        let early = try await bench.write { service, txn throws(StoreFailure) in try service.expireDue(now: start.advanced(by: .milliseconds(119_999)), in: &txn) }
        let due = try await bench.write { service, txn throws(StoreFailure) in try service.expireDue(now: start.advanced(by: .seconds(120)), in: &txn) }
        let phase = try await bench.phase("t1")
        let requested = try await bench.requestedFlows()
        let sends = try await bench.toDeviceSends()

        // Assert
        #expect(deadline == start.advanced(by: .seconds(120)))
        #expect(early == 0)
        #expect(due == 1)
        #expect(phase == .done(.timedOut))
        #expect(requested.isEmpty)
        #expect(sends.isEmpty)
    }

    /// A request whose timestamp is 9 minutes old when it arrives lapses 1 minute after receipt, 10 minutes after its
    /// timestamp.
    @Test func oldRequestPromptEndsTenMinutesAfterItsTimestamp() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        let start = VerificationBench.start
        try await bench.receive(.request, VerificationBench.request("t1", timestamp: start.advanced(by: .seconds(-540))))

        // Act
        let deadline = try await bench.requestedFlows().first?.expiresAt
        let early = try await bench.write { service, txn throws(StoreFailure) in try service.expireDue(now: start.advanced(by: .milliseconds(59_999)), in: &txn) }
        let due = try await bench.write { service, txn throws(StoreFailure) in try service.expireDue(now: start.advanced(by: .seconds(60)), in: &txn) }

        // Assert
        #expect(deadline == start.advanced(by: .seconds(60)))
        #expect(early == 0)
        #expect(due == 1)
    }

    /// A request-less start carries no timestamp: its prompt lasts 2 minutes from receipt.
    @Test func legacyStartPromptEndsTwoMinutesAfterReceipt() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        let start = VerificationBench.start

        // Act
        try await bench.receive(.start, VerificationBench.legacyStart("t1"))
        let deadline = try await bench.requestedFlows().first?.expiresAt
        let due = try await bench.write { service, txn throws(StoreFailure) in try service.expireDue(now: start.advanced(by: .seconds(120)), in: &txn) }
        let phase = try await bench.phase("t1")

        // Assert
        #expect(deadline == start.advanced(by: .seconds(120)))
        #expect(due == 1)
        #expect(phase == .done(.timedOut))
    }

    /// Accepting a request leaves the prompt's 2 minutes for the flow's own deadline: 10 minutes from then, and nothing
    /// ends at the old prompt deadline.
    @Test func acceptedRequestUsesTheIdleDeadline() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        let start = VerificationBench.start
        try await bench.receive(.request, VerificationBench.request("t1", timestamp: start))
        let flow = try FlowID("t1")

        // Act
        try await bench.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: flow, in: &txn) }
        let accepted = try await bench.flows().first
        let atPromptDeadline = try await bench.write { service, txn throws(StoreFailure) in try service.expireDue(now: start.advanced(by: .seconds(120)), in: &txn) }

        // Assert
        guard case .ready? = accepted?.phase else {
            Issue.record("the request was not accepted")
            return
        }
        #expect(accepted?.expiresAt == start.advanced(by: .seconds(600)))
        #expect(atPromptDeadline == 0)
    }

    /// A SAS flow that began at the start progresses at 4 and 8 minutes, each inside the 10 minutes of idle time, yet
    /// ends at 10 minutes after it began, timed out with `m.timeout` to the peer.
    @Test func progressingFlowTimesOutTenMinutesAfterItStarted() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        let start = VerificationBench.start
        let stored = try Self.acceptedSas(startedAt: start)
        try await bench.write { _, txn throws(StoreFailure) in try VerificationFlowStore.save(stored, own: SendHarness.me, in: &txn) }
        let bobKey = try Curve25519PrivateKey.generate().publicKey.base64

        // Act
        bench.clock.set(start.advanced(by: .seconds(240)))
        try await bench.receive(.key, ["key": .string(bobKey), "transaction_id": "t1"])
        let afterKey = try await bench.flows().first?.expiresAt
        bench.clock.set(start.advanced(by: .seconds(480)))
        try await bench.receive(.mac, ["mac": ["ed25519:BOBDEV": "bWFj"], "keys": "a2V5cw", "transaction_id": "t1"])
        let afterMac = try await bench.flows().first?.expiresAt
        let early = try await bench.write { service, txn throws(StoreFailure) in try service.expireDue(now: start.advanced(by: .milliseconds(599_999)), in: &txn) }
        let due = try await bench.write { service, txn throws(StoreFailure) in try service.expireDue(now: start.advanced(by: .seconds(600)), in: &txn) }
        let phase = try await bench.phase("t1")
        let cancels = try await bench.toDeviceSends().filter { $0.type == "m.key.verification.cancel" }

        // Assert
        #expect(afterKey == start.advanced(by: .seconds(600)))
        #expect(afterMac == start.advanced(by: .seconds(600)))
        #expect(early == 0)
        #expect(due == 1)
        #expect(phase == .done(.timedOut))
        #expect(cancels.map(\.code) == ["m.timeout"])
    }

    /// The instant a flow began is stored with it: a service started anew over the same store (the next owner) still
    /// ends the flow 10 minutes after it began when it progresses 6 minutes in.
    @Test func overallDeadlineSurvivesRestart() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        let start = VerificationBench.start
        let stored = try Self.acceptedSas(startedAt: start)
        try await bench.write { _, txn throws(StoreFailure) in try VerificationFlowStore.save(stored, own: SendHarness.me, in: &txn) }
        let restarted = try await VerificationBench.reopen(bench)
        let bobKey = try Curve25519PrivateKey.generate().publicKey.base64

        // Act
        restarted.clock.set(start.advanced(by: .seconds(360)))
        try await restarted.receive(.key, ["key": .string(bobKey), "transaction_id": "t1"])
        let flow = try await restarted.flows().first

        // Assert
        #expect(flow?.startedAt == start)
        #expect(flow?.expiresAt == start.advanced(by: .seconds(600)))
    }

    /// A placeholder holding Alice's ready for this device's queued request is deleted when its deadline passes before
    /// the request is recorded, and nothing is sent.
    @Test func expiredPlaceholderIsDeletedAndSendsNothing() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        let start = VerificationBench.start
        let transport = bench.transport
        let request = InRoomVerificationRequest(fromDevice: bench.own.device, methods: [.sasV1], to: VerificationBench.alice)
        try await bench.harness.write { txn throws(StoreFailure) in _ = try transport.request(request, to: VerificationBench.alice, in: &txn) }
        try await bench.receive(
            inRoom: try VerificationBench.roomEvent(
                "$alice-ready", type: "m.key.verification.ready", from: VerificationBench.alice, device: "ALICEDEV", relatingTo: "$own-request",
                content: ["methods": ["m.sas.v1"]]))
        let held = try await bench.storedFlowCount()
        let sendsBefore = try await bench.roomSends()

        // Act
        let due = try await bench.write { service, txn throws(StoreFailure) in try service.expireDue(now: start.advanced(by: .seconds(600)), in: &txn) }
        let left = try await bench.storedFlowCount()
        let sendsAfter = try await bench.roomSends()
        let toDevice = try await bench.toDeviceSends()

        // Assert
        #expect(held == 1)
        #expect(due == 1)
        #expect(left == 0)
        #expect(sendsAfter == sendsBefore)
        #expect(toDevice.isEmpty)
    }

    /// Bob's SAS flow `t1` in which this device accepted Bob's start and waits for his key, begun at `startedAt`.
    private static func acceptedSas(startedAt: ServerInstant) throws -> StoredFlow {
        let agreement = SasAgreement(
            side: .accepter, keyAgreement: .curve25519HkdfSha256, mac: .v2, shortCodes: [.emoji, .decimal], canonicalStart: Array("{}".utf8))
        let pinned = PinnedKeys(device: VerificationBench.bobDevice, deviceKey: try Ed25519PrivateKey.generate().publicKey, masterKey: nil)
        return StoredFlow(
            identity: FlowIdentity(
                id: try FlowID("t1"), transport: .toDevice, role: .responder, peerUser: VerificationBench.bob, peerDevice: VerificationBench.bobDevice,
                pinned: pinned),
            state: VerificationFlowState(phase: .sasNegotiating(.acceptSent(agreement)), seen: []), startedAt: startedAt,
            expiresAt: startedAt.advanced(by: .seconds(600)), secrets: try FlowSecrets.generate())
    }
}
