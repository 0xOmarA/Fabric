import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// Which events open a verification flow on this device and which attempts are cancelled (EI 1.24), through EI's
/// service with DC's in-room transport over one store: a request offering no supported method waits for the user's
/// decline, in-room events meant for other people or for another own device's request open nothing and send nothing,
/// and the same device asking again cancels every open attempt with it. Weaker oracle: the peers' events are written
/// from the spec, and what Fabric sends is read from its queued intents, not received by another client.
@Suite(.scratchDirectory)
struct VerificationFlowRulesTests {
    /// Bob's request offers only a method Fabric does not run: the flow waits as a request with no supported method,
    /// nothing is sent on receipt or on Accept, and the user's decline (the band's or the notification's Ignore) sends
    /// one `m.key.verification.cancel` with `m.user` to Bob's device.
    @Test func requestWithoutSupportedMethodWaitsForTheUsersDecline() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        try await bench.receive(.request, VerificationBench.request("t1", methods: ["m.unknown.v1"]))
        let flow = try FlowID("t1")

        // Act
        let requested = try await bench.requestedFlows()
        let sentOnReceipt = try await bench.toDeviceSends()
        let accepted = try await bench.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: flow, in: &txn) }
        let sentOnAccept = try await bench.toDeviceSends()
        try await bench.write { service, txn throws(StoreFailure) in try service.perform(.cancel, on: flow, in: &txn) }
        let sentOnDecline = try await bench.toDeviceSends()

        // Assert
        #expect(requested.map(\.support) == [.noSupportedMethod])
        #expect(requested.map(\.methods) == [[.unknown("m.unknown.v1")]])
        #expect(sentOnReceipt.isEmpty)
        #expect(accepted == .ignored(.notApplicable))
        #expect(sentOnAccept.isEmpty)
        #expect(sentOnDecline.map(\.type) == ["m.key.verification.cancel"])
        #expect(sentOnDecline.map(\.code) == ["m.user"])
        #expect(sentOnDecline.map(\.device) == [VerificationBench.bobDevice])
        #expect(sentOnDecline.map(\.transaction) == ["t1"])
    }

    /// Carol asks Dave in a room this account shares, and Dave's ready, start and key follow: this device keeps no flow,
    /// shows nothing and sends nothing.
    @Test func thirdPartyInRoomVerificationCreatesNoFlowAndSendsNothing() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        let carol = try UserId("@carol:example.org")
        let dave = try UserId("@dave:example.org")
        let events = [
            try VerificationBench.roomRequest("$carol-request", from: carol, device: "CAROLDEV", to: dave),
            try VerificationBench.roomEvent("$dave-ready", type: "m.key.verification.ready", from: dave, device: "DAVEDEV", relatingTo: "$carol-request", content: ["methods": ["m.sas.v1"]]),
            try VerificationBench.roomEvent("$dave-start", type: "m.key.verification.start", from: dave, device: "DAVEDEV", relatingTo: "$carol-request", content: Self.sasStart),
            try VerificationBench.roomEvent("$dave-key", type: "m.key.verification.key", from: dave, device: "DAVEDEV", relatingTo: "$carol-request", content: ["key": "a2V5"]),
        ]

        // Act
        for event in events {
            try await bench.receive(inRoom: event)
        }
        let stored = try await bench.storedFlowCount()
        let flows = try await bench.flows()
        let requested = try await bench.requestedFlows()
        let roomSends = try await bench.roomSends()

        // Assert
        #expect(stored == 0)
        #expect(flows.isEmpty)
        #expect(requested.isEmpty)
        #expect(roomSends.isEmpty)
    }

    /// Another device of the user asks Bob in the room, and Bob's ready answers it: this device keeps no flow and sends
    /// nothing, since the request is not its own.
    @Test func peerReadyToAnotherOwnDeviceRequestIsIgnored() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        let events = [
            try VerificationBench.roomRequest("$own-request", from: SendHarness.me, device: "OTHERDEV", to: VerificationBench.bob),
            try VerificationBench.roomEvent(
                "$bob-ready", type: "m.key.verification.ready", from: VerificationBench.bob, device: "BOBDEV", relatingTo: "$own-request",
                content: ["methods": ["m.sas.v1"]]),
        ]

        // Act
        for event in events {
            try await bench.receive(inRoom: event)
        }
        let stored = try await bench.storedFlowCount()
        let roomSends = try await bench.roomSends()

        // Assert
        #expect(stored == 0)
        #expect(roomSends.isEmpty)
    }

    /// While this device's own request to Alice is queued (DC's send rows say so for Alice in this room, not for Bob),
    /// Alice's ready for it waits in a placeholder no reader shows; once the request's event ID is recorded the flow
    /// takes the ready and shows as ready. Before any request is queued a ready of Alice opens nothing.
    @Test func readyBeforeOwnRequestIsRecordedWaitsOnlyWhileTheRequestIsOnItsWay() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        let early = try VerificationBench.roomEvent(
            "$alice-early", type: "m.key.verification.ready", from: VerificationBench.alice, device: "ALICEDEV", relatingTo: "$unknown",
            content: ["methods": ["m.sas.v1"]])
        let ready = try VerificationBench.roomEvent(
            "$alice-ready", type: "m.key.verification.ready", from: VerificationBench.alice, device: "ALICEDEV", relatingTo: "$own-request",
            content: ["methods": ["m.sas.v1"]])

        // Act
        try await bench.receive(inRoom: early)
        let beforeQueue = try await bench.storedFlowCount()
        let queued = try await bench.write { service, txn throws(StoreFailure) in try service.start(.user(VerificationBench.alice), in: &txn) }
        let transport = bench.transport
        let pending = try await bench.harness.write { txn throws(StoreFailure) in
            [
                try transport.ownRequest(to: VerificationBench.alice, in: VerificationBench.room, in: txn),
                try transport.ownRequest(to: VerificationBench.bob, in: VerificationBench.room, in: txn),
            ]
        }
        try await bench.receive(inRoom: ready)
        let held = try await bench.flows()
        let heldRows = try await bench.storedFlowCount()
        let event = try EventId("$own-request")
        try await bench.write { service, txn throws(StoreFailure) in
            try service.recordInRoomRequest(event, room: VerificationBench.room, to: VerificationBench.alice, in: &txn)
        }
        let adopted = try await bench.flows()

        // Assert
        #expect(beforeQueue == 0)
        #expect(queued == .requestedInRoom)
        #expect(pending == [.unrecorded, .absent])
        #expect(held.isEmpty)
        #expect(heldRows == 1)
        #expect(adopted.map(\.id) == [FlowID(event: event)])
        guard case .ready? = adopted.first?.phase else {
            Issue.record("the adopted flow did not take the buffered ready")
            return
        }
    }

    /// DC's send rows report this device's request to Alice as on its way from the moment it is queued until the
    /// server returns its event ID, which records the flow in the same transaction; then no longer.
    @Test func ownRequestIsUnrecordedOnlyUntilItsSendReturns() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        let transport = bench.transport
        let request = InRoomVerificationRequest(fromDevice: bench.own.device, methods: [.sasV1], to: VerificationBench.alice)
        try await bench.harness.write { txn throws(StoreFailure) in _ = try transport.request(request, to: VerificationBench.alice, in: &txn) }
        let queued = try await bench.harness.write { txn throws(StoreFailure) in
            try transport.ownRequest(to: VerificationBench.alice, in: VerificationBench.room, in: txn)
        }
        let send = try #require(try await bench.roomSendIntents().first)

        // Act
        let outcome = await bench.runUntilDone(send)
        let recorded = try await bench.harness.write { txn throws(StoreFailure) in
            try transport.ownRequest(to: VerificationBench.alice, in: VerificationBench.room, in: txn)
        }

        // Assert
        #expect(queued == .unrecorded)
        #expect(outcome == .succeeded)
        #expect(recorded == .absent)
    }

    /// Bob's device sends a second to-device request while the first is open: both flows end cancelled with the cause
    /// `repeatedAttempt`, and each gets its own `m.unexpected_message` cancel.
    @Test func secondRequestFromSameDeviceCancelsBoth() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        try await bench.receive(.request, VerificationBench.request("t1"))

        // Act
        try await bench.receive(.request, VerificationBench.request("t2"))
        let first = try await bench.phase("t1")
        let second = try await bench.phase("t2")
        let sends = try await bench.toDeviceSends()

        // Assert
        let repeated = VerificationPhase.done(.cancelled(by: .local(.repeatedAttempt), code: .unexpectedMessage))
        #expect(first == repeated)
        #expect(second == repeated)
        #expect(sends.map(\.transaction) == ["t1", "t2"])
        #expect(sends.map(\.code) == ["m.unexpected_message", "m.unexpected_message"])
        #expect(sends.map(\.device) == [VerificationBench.bobDevice, VerificationBench.bobDevice])
    }

    /// Bob's device asks in the room and then by to-device message: both attempts are cancelled, the in-room one by a
    /// cancel relating to its request.
    @Test func inRoomAndToDeviceRequestsFromSameDeviceCancelBoth() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        try await bench.receive(inRoom: try VerificationBench.roomRequest("$bob-request", from: VerificationBench.bob, device: "BOBDEV", to: SendHarness.me))

        // Act
        try await bench.receive(.request, VerificationBench.request("t1"))
        let inRoom = try await bench.phase("$bob-request")
        let toDevice = try await bench.phase("t1")
        let roomSends = try await bench.roomSends()
        let toDeviceSends = try await bench.toDeviceSends()

        // Assert
        let repeated = VerificationPhase.done(.cancelled(by: .local(.repeatedAttempt), code: .unexpectedMessage))
        #expect(inRoom == repeated)
        #expect(toDevice == repeated)
        #expect(roomSends.map(\.type) == ["m.key.verification.cancel"])
        #expect(roomSends.map(\.relatesTo) == ["$bob-request"])
        #expect(roomSends.map(\.code) == ["m.unexpected_message"])
        #expect(toDeviceSends.map(\.transaction) == ["t1"])
        #expect(toDeviceSends.map(\.code) == ["m.unexpected_message"])
    }

    /// Requests from two devices of Bob are two attempts, each from its own device: both stay open, nothing is sent, and
    /// the reader lists the one received last first (the one a single prompt offers), though its old timestamp gives it
    /// the earlier prompt deadline.
    @Test func requestsFromTwoDevicesOfOneUserStayOpen() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        let start = VerificationBench.start
        try await bench.receive(.request, VerificationBench.request("t1", device: VerificationBench.bobDevice, timestamp: start))
        bench.clock.set(start.advanced(by: .seconds(30)))

        // Act
        try await bench.receive(.request, VerificationBench.request("t2", device: VerificationBench.bobPhone, timestamp: start.advanced(by: .seconds(-570))))
        let requested = try await bench.requestedFlows()
        let sends = try await bench.toDeviceSends()

        // Assert
        #expect(requested.map(\.id.rawValue) == ["t2", "t1"])
        #expect(requested.map(\.expiresAt) == [start.advanced(by: .seconds(30)), start.advanced(by: .seconds(120))])
        #expect(sends.isEmpty)
    }

    /// Bob cancels his first request and asks again: the new request is not a repeat and waits for the user.
    @Test func requestAfterEarlierFlowEndedIsAccepted() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        try await bench.receive(.request, VerificationBench.request("t1"))
        try await bench.receive(.cancel, VerificationBench.cancel("t1", code: "m.user"))

        // Act
        try await bench.receive(.request, VerificationBench.request("t2"))
        let requested = try await bench.requestedFlows()
        let sends = try await bench.toDeviceSends()

        // Assert
        #expect(requested.map(\.id.rawValue) == ["t2"])
        #expect(sends.isEmpty)
    }

    /// Bob's in-room request is answered by another device of the user (its ready in the room): the flow here ends as
    /// answered elsewhere and nothing is sent; to-device, Bob's `m.accepted` cancel ends it the same way.
    @Test func requestAnsweredOnAnotherOwnDeviceEndsWithoutAWord() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        try await bench.receive(inRoom: try VerificationBench.roomRequest("$bob-request", from: VerificationBench.bob, device: "BOBDEV", to: SendHarness.me))
        try await bench.receive(.request, VerificationBench.request("t1", device: VerificationBench.bobPhone))
        let otherDeviceReady = try VerificationBench.roomEvent(
            "$own-ready", type: "m.key.verification.ready", from: SendHarness.me, device: "OTHERDEV", relatingTo: "$bob-request",
            content: ["methods": ["m.sas.v1"]])

        // Act
        try await bench.receive(inRoom: otherDeviceReady)
        try await bench.receive(.cancel, VerificationBench.cancel("t1", code: "m.accepted"))
        let inRoom = try await bench.phase("$bob-request")
        let toDevice = try await bench.phase("t1")
        let roomSends = try await bench.roomSends()
        let toDeviceSends = try await bench.toDeviceSends()

        // Assert
        #expect(inRoom == .done(.cancelled(by: .peer, code: .accepted)))
        #expect(toDevice == .done(.cancelled(by: .peer, code: .accepted)))
        #expect(roomSends.isEmpty)
        #expect(toDeviceSends.isEmpty)
    }

    /// The content of a SAS start.
    private static let sasStart: [String: JSONValue] = [
        "method": "m.sas.v1", "key_agreement_protocols": ["curve25519-hkdf-sha256"], "hashes": ["sha256"],
        "message_authentication_codes": ["hkdf-hmac-sha256.v2"], "short_authentication_string": ["decimal", "emoji"],
    ]
}
