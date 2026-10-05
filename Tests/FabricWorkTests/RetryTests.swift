import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// Application of the central retry policy, dependencies and cancellation (backbone 4.4, 4.6; DC 5.1 to 5.3;
/// attack R1-P11).
@Suite(.scratchDirectory) struct RetryTests {
    /// Path recovery resets an intent's attempts at most once per 60 s: a flap right after acquisition (which
    /// already reset them) changes nothing, a flap 60 s later resets them and retries at once, and a second flap
    /// at the same instant changes nothing, so a flapping path cannot hold backoff at its first step.
    @Test func attemptResetsAtMostOncePerMinute() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, Array(repeating: .failBeforeDelivery(.serverTransient), count: 10))
        let clock = ManualClock()
        let conditions = TestConditions()
        let harness = try EngineHarness(
            owner: try await fixture.owner(), server: server, conditions: conditions, time: .manual(clock))
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "flaky", txnId: .generate()))
        _ = try await harness.insert(send)
        let running = harness.startEngine()
        try await eventually("the first failure") {
            try await harness.owner.header(send.id).attempts == 1 && clock.sleeperCount == 1
        }

        // Act
        conditions.setPath(.unsatisfied)
        conditions.setPath(.satisfied)
        try await Task.sleep(for: .milliseconds(200))
        let afterEarlyFlap = try await harness.owner.header(send.id).attempts
        clock.advance(by: .seconds(60))
        try await eventually("the timed retry fails") {
            try await harness.owner.header(send.id).attempts == 2 && clock.sleeperCount == 1
        }
        conditions.setPath(.unsatisfied)
        conditions.setPath(.satisfied)
        try await eventually("the reset retry fails") { await server.requests(of: .send).count == 3 }
        try await eventually("the reset retry recorded") { try await harness.owner.header(send.id).attempts == 1 }
        conditions.setPath(.unsatisfied)
        conditions.setPath(.satisfied)
        try await Task.sleep(for: .milliseconds(200))
        let afterSecondFlap = try await harness.owner.header(send.id).attempts
        let requests = await server.requests(of: .send).count
        await running.stop()

        // Assert
        #expect(afterEarlyFlap == 1)
        #expect(afterSecondFlap == 1)
        #expect(requests == 3)
    }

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
        clock.advance(by: .seconds(60))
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
        clock.advance(by: .seconds(60))
        try await eventually("the intent fails") { try await harness.owner.header(send.id).state == .failed }
        let row = try await harness.owner.header(send.id)
        await running.stop()

        // Assert
        #expect(row.terminalReason == .known(.localFault))
        #expect(await server.requests(of: .send).count == 2)
    }

    /// A step rejected for its credentials waits for the next credential generation and then resends, without
    /// counting an attempt (backbone 4.6 `waitForCredentials`).
    @Test func credentialsRejectedStepResumesWhenTheGenerationChanges() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.failBeforeDelivery(.credentialsRejected)])
        let conditions = TestConditions()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, conditions: conditions)
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "after refresh", txnId: .generate()))
        _ = try await harness.insert(send)
        let running = harness.startEngine()
        try await eventually("the rejected attempt") { await server.requests(of: .send).count == 1 }
        try await Task.sleep(for: .milliseconds(100))
        let attemptsWhileWaiting = try await harness.owner.header(send.id).attempts

        // Act
        conditions.renewCredentials()
        try await eventually("the resend delivers") { await server.timeline == ["after refresh"] }
        await running.stop()

        // Assert
        #expect(attemptsWhileWaiting == 0)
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

    /// Cancelling an item that has no frozen bytes deletes it, resolves its handle `cancelled` and parks its
    /// `mustSucceedFirst` dependents (backbone 4.4, DC 12.7).
    @Test func cancelBeforeFreezeDeletesTheIntentAndParksItsDependents() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        let conditions = TestConditions(path: .unsatisfied)
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, conditions: conditions)
        let room = try TestRooms.r()
        let item = newIntent(SendKind.self, SendPayload(room: room, body: "never", txnId: .generate()))
        let reaction = newIntent(
            SendKind.self, SendPayload(room: try TestRooms.s(), body: "reaction", txnId: .generate()),
            dependencies: [IntentDependency(target: item.id, kind: .mustSucceedFirst)])
        _ = try await harness.insert(item)
        _ = try await harness.insert(reaction)
        let running = harness.startEngine()
        try await eventually("the item composed") {
            try await harness.owner.header(item.id).step == SendStep.freeze.rawValue
        }
        let handle = running.engine.handle(for: item.id)
        let waiting = Task { await handle.outcome() }
        try await Task.sleep(for: .milliseconds(50))

        // Act
        let cancel = try await running.engine.cancel(item.id)
        let outcome = await waiting.value
        conditions.setPath(.satisfied)
        let reactionOutcome = await running.engine.handle(for: reaction.id).outcome()
        await running.stop()

        // Assert
        #expect(cancel == .cancelled)
        #expect(outcome == .cancelled)
        #expect(reactionOutcome == .parked(.dependencyFailed(item.id)))
        #expect(try await harness.owner.header(item.id) == .noRow)
        #expect(await server.requests.isEmpty)
    }
}
