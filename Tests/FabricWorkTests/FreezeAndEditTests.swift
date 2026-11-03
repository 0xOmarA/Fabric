import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// Freezing just in time and edits around frozen bytes (backbone 4.4; DC 12.7; attack R2-INTEGRITY-09; BB-A31
/// engine part, unit variant with the fake server; the integration test BB-A31 is W7.1's).
@Suite(.scratchDirectory) struct FreezeAndEditTests {
    /// A `.freezesRequest` step waits while its request cannot go out: offline, the head's freeze has not run
    /// (no bytes frozen, the item stays editable) and the item behind it has not even composed; once the path is
    /// satisfied both freeze and go out in lane order.
    @Test func freezesRequestStepWaitsUntilTheRequestCanBeIssued() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let conditions = TestConditions(path: .unsatisfied)
        let harness = try EngineHarness(
            owner: try await fixture.owner(), server: server, conditions: conditions, time: time.timeSource)
        let room = try TestRooms.r()
        let head = newIntent(SendKind.self, SendPayload(room: room, body: "first", txnId: .generate()))
        let behind = newIntent(SendKind.self, SendPayload(room: room, body: "second", txnId: .generate()))
        _ = try await harness.insert(head)
        _ = try await harness.insert(behind)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let headWhileOffline = try await harness.owner.header(head.id)
        let headPayloadWhileOffline = try await harness.owner.payload(head.id, as: SendKind.self)
        let behindWhileOffline = try await harness.owner.header(behind.id)
        let requestsWhileOffline = await server.requests.count

        // Act
        conditions.setPath(.satisfied)
        await time.settle()
        let rows = try await harness.owner.allIntents()
        await engine.stop()

        // Assert
        #expect(headWhileOffline.step == SendStep.freeze.rawValue)
        #expect(headWhileOffline.state == .pending)
        #expect(headPayloadWhileOffline == .found(SendPayload(room: room, body: "first", txnId: head.payload.txnId)))
        #expect(behindWhileOffline.step == SendStep.compose.rawValue)
        #expect(requestsWhileOffline == 0)
        #expect(await server.timeline == ["first", "second"])
        #expect(await server.requests(of: .send).map(\.body) == ["first", "second"])
        #expect(rows.isEmpty)
    }

    /// A readiness condition that does not hold (a custody mirror that cannot be written yet) holds a send at
    /// its freeze step without writing anything: no bytes frozen, attempts and last failure unchanged, no park
    /// and no request; once the condition holds, the send freezes once and goes out once (backbone 4.4,
    /// attack R3-INTEGRITY-11).
    @Test func readinessWaitWritesNothingAndIsNeverAPark() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let gate = ReadinessGate()
        let freezes = StepCounter()
        var kinds = IntentKindRegistry()
        try kinds.register(GatedSendKind(send: SendKind(server: server), gate: gate, freezes: freezes))
        let harness = EngineHarness(
            owner: try await fixture.owner(), kinds: kinds, conditions: TestConditions(), time: time.timeSource)
        let room = try TestRooms.r()
        let item = newIntent(GatedSendKind.self, SendPayload(room: room, body: "gated", txnId: .generate()))
        _ = try await harness.insert(item)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let waitersAtTheGate = gate.waiterCount
        let waitingRow = try await harness.owner.header(item.id)
        let waitingPayload = try await harness.owner.payload(item.id, as: GatedSendKind.self)
        let waitingFailure = try await harness.owner.lastFailure(item.id)
        let freezesWhileWaiting = freezes.value
        let requestsWhileWaiting = await server.requests.count

        // Act
        gate.open()
        await time.settle()
        let rowAfterTheGate = try await harness.owner.header(item.id)
        await engine.stop()

        // Assert
        #expect(waitersAtTheGate == 1)
        #expect(rowAfterTheGate == .noRow)
        #expect(waitingRow.state == .pending)
        #expect(waitingRow.step == SendStep.freeze.rawValue)
        #expect(waitingRow.attempts == 0)
        #expect(waitingRow.parkReason == .absent)
        #expect(waitingPayload == .found(SendPayload(room: room, body: "gated", txnId: item.payload.txnId)))
        #expect(waitingFailure.isEmpty)
        #expect(freezesWhileWaiting == 0)
        #expect(requestsWhileWaiting == 0)
        #expect(freezes.value == 1)
        #expect(await server.requests(of: .send).map(\.body) == ["gated"])
        #expect(await server.timeline == ["gated"])
    }

    /// An item edited while waiting offline has no frozen bytes: the edit applies in place and the server holds
    /// the edited text once, with no replacement (BB-A31 second half, engine part).
    @Test func editWhileWaitingOfflineIsSentOnceWithTheEditedText() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let conditions = TestConditions(path: .unsatisfied)
        let harness = try EngineHarness(
            owner: try await fixture.owner(), server: server, conditions: conditions, time: time.timeSource)
        let item = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "original", txnId: .generate()))
        _ = try await harness.insert(item)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let waitingStep = try await harness.owner.header(item.id).step

        // Act
        let edit = try await engine.amend(item.id, as: SendKind.self) { $0.edited("edited") }
        conditions.setPath(.satisfied)
        await time.settle()
        let rowAfterDelivery = try await harness.owner.header(item.id)
        await engine.stop()

        // Assert
        #expect(waitingStep == SendStep.freeze.rawValue)
        #expect(edit == .applied)
        #expect(rowAfterDelivery == .noRow)
        #expect(await server.timeline == ["edited"])
        #expect(await server.requests(of: .send).map(\.body) == ["edited"])
    }

    /// Once bytes are frozen they count as possibly delivered: the send's response is lost, ownership moves to
    /// another process, and the user's edit is refused in place (`bytesFrozen`); the original is resent with the
    /// same transaction ID (the server keeps it once) and the replacement the caller queues behind it follows
    /// (BB-A31 first half, engine part).
    @Test func editAfterFrozenBytesBecomesReplacement() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.deliverAndDropResponse])
        let time = ManualTimeSource()
        let room = try TestRooms.r()
        let item = newIntent(SendKind.self, SendPayload(room: room, body: "original", txnId: .generate()))
        let first = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        _ = try await first.insert(item)
        let firstEngine = first.engine()
        _ = try await firstEngine.runUntilQuiescent()
        let attemptsAfterTheLostResponse = try await first.owner.header(item.id).attempts
        await firstEngine.stop()
        await first.owner.release()
        let second = try EngineHarness(owner: try await fixture.owner(role: .host), server: server, time: time.timeSource)
        let engine = second.engine()

        // Act
        let edit = try await engine.amend(item.id, as: SendKind.self) { $0.edited("edited") }
        let replacement = newIntent(
            SendKind.self, SendPayload(room: room, body: "* edited", txnId: .generate()),
            dependencies: [IntentDependency(target: item.id, kind: .mustSucceedFirst)])
        _ = try await second.insert(replacement)
        _ = try await engine.runUntilQuiescent()
        let rows = try await second.owner.allIntents()
        await engine.stop()

        // Assert
        #expect(attemptsAfterTheLostResponse == 1)
        #expect(rows.isEmpty)
        #expect(edit == .bytesFrozen)
        #expect(await server.timeline == ["original", "* edited"])
        let originalRequests = await server.requests(of: .send).filter { $0.key == item.payload.txnId.rawValue }
        #expect(originalRequests.map(\.body) == ["original", "original"])
    }
}
