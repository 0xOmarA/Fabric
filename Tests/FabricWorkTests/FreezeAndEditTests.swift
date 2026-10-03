import FabricCore
import FabricStore
import FabricWork
import Testing

/// Freezing just in time and edits around frozen bytes (backbone 4.4; DC 12.7; attack R2-INTEGRITY-09; BB-A31
/// engine part, unit variant with the fake server; the integration test BB-A31 is W7.1's).
struct FreezeAndEditTests {
    /// A `.freezesRequest` step waits while its request cannot go out: offline, the head's freeze has not run
    /// (no bytes frozen, the item stays editable) and the item behind it has not even composed; once the path is
    /// satisfied both freeze and go out in lane order.
    @Test func freezesRequestStepWaitsUntilTheRequestCanBeIssued() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        let conditions = TestConditions(path: .unsatisfied)
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, conditions: conditions)
        let room = try TestRooms.r()
        let head = newIntent(SendKind.self, SendPayload(room: room, body: "first", txnId: .generate()))
        let behind = newIntent(SendKind.self, SendPayload(room: room, body: "second", txnId: .generate()))
        _ = try await harness.insert(head)
        _ = try await harness.insert(behind)
        let running = harness.startEngine()
        try await eventually("the head composed") {
            try await harness.owner.header(head.id).step == SendStep.freeze.rawValue
        }
        let headWhileOffline = try await harness.owner.payload(head.id, as: SendKind.self)
        let behindWhileOffline = try await harness.owner.header(behind.id)
        let requestsWhileOffline = await server.requests.count

        // Act
        conditions.setPath(.satisfied)
        try await eventually("both sends delivered") { await server.timeline.count == 2 }
        await running.stop()

        // Assert
        #expect(headWhileOffline == .found(SendPayload(room: room, body: "first", txnId: head.payload.txnId)))
        #expect(behindWhileOffline.step == SendStep.compose.rawValue)
        #expect(requestsWhileOffline == 0)
        #expect(await server.timeline == ["first", "second"])
    }

    /// An item edited while waiting offline has no frozen bytes: the edit applies in place and the server holds
    /// the edited text once, with no replacement (BB-A31 second half, engine part).
    @Test func editWhileWaitingOfflineIsSentOnceWithTheEditedText() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        let conditions = TestConditions(path: .unsatisfied)
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, conditions: conditions)
        let item = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "original", txnId: .generate()))
        _ = try await harness.insert(item)
        let running = harness.startEngine()
        try await eventually("the item composed") {
            try await harness.owner.header(item.id).step == SendStep.freeze.rawValue
        }

        // Act
        let edit = try await running.engine.amend(item.id, as: SendKind.self) { $0.edited("edited") }
        conditions.setPath(.satisfied)
        try await eventually("the item delivered") { await server.timeline.count == 1 }
        await running.stop()

        // Assert
        #expect(edit == .applied)
        #expect(await server.timeline == ["edited"])
        #expect(await server.requests(of: .send).map(\.body) == ["edited"])
    }

    /// Once bytes are frozen they count as possibly delivered: the send's response is lost, ownership moves to
    /// another process, and the user's edit is refused in place (`bytesFrozen`); the original is resent with the
    /// same transaction ID (the server keeps it once) and the replacement the caller queues behind it follows
    /// (BB-A31 first half, engine part).
    @Test func editAfterFrozenBytesBecomesReplacement() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.deliverAndDropResponse])
        let clock = ManualClock()
        let room = try TestRooms.r()
        let item = newIntent(SendKind.self, SendPayload(room: room, body: "original", txnId: .generate()))
        let first = try EngineHarness(owner: try await fixture.owner(), server: server, time: .manual(clock))
        _ = try await first.insert(item)
        let firstRun = first.startEngine()
        try await eventually("the lost response recorded") { try await first.owner.header(item.id).attempts == 1 }
        await firstRun.stop()
        await first.owner.release()
        let second = try EngineHarness(owner: try await fixture.owner(role: .host), server: server, time: .manual(clock))
        let engine = IntentEngine(
            writer: second.owner.writer, readers: second.owner.readers, feed: second.owner.feed, kinds: second.kinds,
            conditions: second.conditions, time: .manual(clock), jitter: .none)

        // Act
        let edit = try await engine.amend(item.id, as: SendKind.self) { $0.edited("edited") }
        let replacement = newIntent(
            SendKind.self, SendPayload(room: room, body: "* edited", txnId: .generate()),
            dependencies: [IntentDependency(target: item.id, kind: .mustSucceedFirst)])
        _ = try await second.insert(replacement)
        let secondRun = RunningEngine(engine)
        try await eventually("original and replacement delivered") { await server.timeline.count == 2 }
        await secondRun.stop()

        // Assert
        #expect(edit == .bytesFrozen)
        #expect(await server.timeline == ["original", "* edited"])
        let originalRequests = await server.requests(of: .send).filter { $0.key == item.payload.txnId.rawValue }
        #expect(originalRequests.map(\.body) == ["original", "original"])
    }
}
