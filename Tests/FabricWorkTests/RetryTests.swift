import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// Application of the central retry policy, dependencies and cancellation (backbone 4.4, 4.6; DC 5.1 to 5.3;
/// attack R1-P11).
@Suite(.scratchDirectory) struct RetryTests {
    /// A stored attempt count already at the largest value stays there when the next transient failure is
    /// counted: the engine neither traps nor starts counting from the first attempt again. The count is
    /// overwritten after the first failure, so the acquisition reset has already run.
    @Test func exhaustedAttemptCountSaturatesOnTheNextFailure() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, Array(repeating: .failBeforeDelivery(.serverTransient), count: 2))
        let clock = ManualClock()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: .manual(clock))
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "worn", txnId: .generate()))
        _ = try await harness.insert(send)
        let running = harness.startEngine()
        try await eventually("the first failure") {
            try await harness.owner.header(send.id).attempts == 1 && clock.sleeperCount == 1
        }
        try await harness.owner.write { txn throws(StoreFailure) in
            try txn.execute(IntentCounterOverwrite.attempts, Parameters(Int64.max, send.id.bytes), effect: .bookkeeping)
        }

        // Act
        await clock.advance(by: .seconds(60))
        try await eventually("the second failure") {
            await server.requests(of: .send).count == 2 && clock.sleeperCount == 1
        }
        let row = try await harness.owner.header(send.id)
        await running.stop()

        // Assert
        #expect(row.state == .pending)
        #expect(row.attempts == Int64.max)
        #expect(try await harness.owner.lastFailure(send.id) == [FailureClass.serverTransient.name.rawValue])
    }

    /// A negative stored attempt count is a corrupt row: the engine fails the intent as a local fault on its
    /// next transient failure instead of treating the count as the first attempt and restarting backoff. The
    /// count is overwritten after the first failure, once the intent is at its remote step.
    @Test func negativeAttemptCountFailsTheIntentAsALocalFault() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, Array(repeating: .failBeforeDelivery(.serverTransient), count: 2))
        let clock = ManualClock()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: .manual(clock))
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "corrupt", txnId: .generate()))
        _ = try await harness.insert(send)
        let running = harness.startEngine()
        try await eventually("the first failure") {
            try await harness.owner.header(send.id).attempts == 1 && clock.sleeperCount == 1
        }
        try await harness.owner.write { txn throws(StoreFailure) in
            try txn.execute(IntentCounterOverwrite.attempts, Parameters(Int64(-1), send.id.bytes), effect: .bookkeeping)
        }

        // Act
        await clock.advance(by: .seconds(60))
        try await eventually("the intent fails") { try await harness.owner.header(send.id).state == .failed }
        let row = try await harness.owner.header(send.id)
        await running.stop()

        // Assert
        #expect(row.terminalReason == .known(.localFault))
        #expect(await server.requests(of: .send).count == 2)
    }

    /// A `mustSucceedFirst` dependent of an intent that fails for good parks with `dependencyFailed` and never
    /// runs (DC 5.1).
    @Test func mustSucceedFirstDependentParksWhenItsDependencyFails() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.createRoom, [.reject("M_FORBIDDEN")])
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server)
        let create = newIntent(CreateRoomKind.self, KeyPayload(key: "dm"))
        let message = newIntent(
            SendKind.self, SendPayload(room: try TestRooms.r(), body: "first message", txnId: .generate()),
            dependencies: [IntentDependency(target: create.id, kind: .mustSucceedFirst)])
        _ = try await harness.insert(create)
        _ = try await harness.insert(message)
        let running = harness.startEngine()

        // Act
        let outcome = await running.engine.handle(for: message.id).outcome()
        await running.stop()

        // Assert
        #expect(outcome == .parked(.dependencyFailed(create.id)))
        #expect(try await harness.owner.header(create.id).state == .failed)
        #expect(await server.requests(of: .send).isEmpty)
    }

    /// A `mustAttemptFirst` dependent runs once its dependency completed one attempt, even though the dependency
    /// keeps retrying, so a slow remote server never blocks it (C31).
    @Test func mustAttemptFirstDependentRunsAfterOneFailedAttempt() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.createRoom, [.failBeforeDelivery(.serverTransient)])
        let clock = ManualClock()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: .manual(clock))
        let slow = newIntent(CreateRoomKind.self, KeyPayload(key: "slow"))
        let message = newIntent(
            SendKind.self, SendPayload(room: try TestRooms.r(), body: "not blocked", txnId: .generate()),
            dependencies: [IntentDependency(target: slow.id, kind: .mustAttemptFirst)])
        _ = try await harness.insert(slow)
        _ = try await harness.insert(message)
        let running = harness.startEngine()

        // Act
        try await eventually("the dependent delivers") { await server.timeline == ["not blocked"] }
        let slowRow = try await harness.owner.header(slow.id)
        await running.stop()

        // Assert
        #expect(slowRow.state == .pending)
        #expect(slowRow.attempts == 1)
        #expect(await server.rooms.isEmpty)
    }

}
