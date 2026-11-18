import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// Application of the central retry policy, dependencies and cancellation (backbone 4.4, 4.6; DC 5.1 to 5.3;
/// attack R1-P11). Every engine runs on a manual clock and is asserted once it is quiescent, so an absence (no reset, no
/// request, no counted attempt) is read after the engine had every chance to act.
@Suite(.scratchDirectory) struct RetryTests {
    /// Path recovery resets an intent's attempts at most once per 60 s of the engine's clock: a flap right after
    /// acquisition (which already reset them) and a flap one nanosecond before the 60 s are up change nothing, while
    /// the retry timer alone keeps counting failures (2, 4, 8 and 16 s apart, the next one 32 s after the fourth, at
    /// 62 s); a flap at exactly 60 s resets them and retries at once, whose failure is retried after the first step's
    /// backoff, and a second flap at the same instant changes nothing, so a flapping path cannot hold backoff at its
    /// first step.
    @Test func attemptCountResetsOnceAtSixtyManualSeconds() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, Array(repeating: .failBeforeDelivery(.serverTransient), count: 10))
        let time = ManualTimeSource()
        let conditions = TestConditions()
        let harness = try EngineHarness(
            owner: try await fixture.owner(), server: server, conditions: conditions, time: time.timeSource)
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "flaky", txnId: .generate()))
        _ = try await harness.insert(send)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let afterFirstFailure = try await RetryReading.read(send, harness: harness, server: server, time: time)

        // Act
        await Self.flap(conditions, time: time)
        let afterEarlyFlap = try await RetryReading.read(send, harness: harness, server: server, time: time)
        await time.advance(by: RetryPolicy.attemptResetInterval - .nanoseconds(1))
        await Self.flap(conditions, time: time)
        let beforeTheInterval = try await RetryReading.read(send, harness: harness, server: server, time: time)
        await time.advance(by: .nanoseconds(1))
        await Self.flap(conditions, time: time)
        let atTheInterval = try await RetryReading.read(send, harness: harness, server: server, time: time)
        await Self.flap(conditions, time: time)
        let afterSecondFlap = try await RetryReading.read(send, harness: harness, server: server, time: time)
        await engine.stop()

        // Assert
        let firstStep = RetryPolicy.backoff(profile: .userVisible, attempt: .first, jitter: .none)
        #expect(afterFirstFailure == RetryReading(attempts: 1, requests: 1, nextRetry: firstStep))
        #expect(afterEarlyFlap == RetryReading(attempts: 1, requests: 1, nextRetry: firstStep))
        #expect(beforeTheInterval == RetryReading(attempts: 5, requests: 5, nextRetry: firstStep + .nanoseconds(1)))
        #expect(atTheInterval == RetryReading(attempts: 1, requests: 6, nextRetry: firstStep))
        #expect(afterSecondFlap == RetryReading(attempts: 1, requests: 6, nextRetry: firstStep))
    }

    /// A stored attempt count already at the largest value stays there when the next transient failure is
    /// counted: the engine neither traps nor starts counting from the first attempt again. The count is
    /// overwritten after the first failure, so the acquisition reset has already run.
    @Test func exhaustedAttemptCountSaturatesOnTheNextFailure() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, Array(repeating: .failBeforeDelivery(.serverTransient), count: 2))
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "worn", txnId: .generate()))
        _ = try await harness.insert(send)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let afterFirstFailure = try await RetryReading.read(send, harness: harness, server: server, time: time)
        try await harness.owner.write { txn throws(StoreFailure) in
            try txn.execute(IntentCounterOverwrite.attempts, Parameters(Int64.max, send.id.bytes), effect: .bookkeeping)
        }

        // Act
        await time.advance(by: RetryPolicy.backoff(profile: .userVisible, attempt: .first, jitter: .none))
        let row = try await harness.owner.header(send.id)
        let requests = await server.requests(of: .send).count
        let sleepers = time.sleeperCount
        await engine.stop()

        // Assert
        #expect(afterFirstFailure == RetryReading(attempts: 1, requests: 1, nextRetry: .seconds(2)))
        #expect(requests == 2)
        #expect(sleepers == 1)
        #expect(row.state == .pending)
        #expect(row.attempts == Int64.max)
        #expect(try await harness.owner.lastFailure(send.id) == [FailureClass.serverTransient.name.rawValue])
    }

    /// A negative stored attempt count is a corrupt row: the engine fails the intent as a local fault on its
    /// next transient failure instead of treating the count as the first attempt and restarting backoff. The
    /// count is overwritten after the first failure, once the intent is at its remote step.
    @Test func negativeAttemptCountFailsTheIntentAsALocalFault() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, Array(repeating: .failBeforeDelivery(.serverTransient), count: 2))
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "corrupt", txnId: .generate()))
        _ = try await harness.insert(send)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let afterFirstFailure = try await RetryReading.read(send, harness: harness, server: server, time: time)
        try await harness.owner.write { txn throws(StoreFailure) in
            try txn.execute(IntentCounterOverwrite.attempts, Parameters(Int64(-1), send.id.bytes), effect: .bookkeeping)
        }

        // Act
        await time.advance(by: RetryPolicy.backoff(profile: .userVisible, attempt: .first, jitter: .none))
        let row = try await harness.owner.header(send.id)
        let sleepers = time.sleeperCount
        await engine.stop()

        // Assert
        #expect(afterFirstFailure == RetryReading(attempts: 1, requests: 1, nextRetry: .seconds(2)))
        #expect(row.state == .failed)
        #expect(row.terminalReason == .known(.localFault))
        #expect(sleepers == 0)
        #expect(await server.requests(of: .send).count == 2)
    }

    /// A step rejected for its credentials waits for the next credential generation with no timer armed and no
    /// attempt counted, and resends once the generation changes (backbone 4.6 `waitForCredentials`).
    @Test func credentialsRejectedSendWaitsUncountedUntilTheNextGeneration() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.failBeforeDelivery(.credentialsRejected)])
        let time = ManualTimeSource()
        let conditions = TestConditions()
        let harness = try EngineHarness(
            owner: try await fixture.owner(), server: server, conditions: conditions, time: time.timeSource)
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "after refresh", txnId: .generate()))
        _ = try await harness.insert(send)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let whileWaiting = try await RetryReading.read(send, harness: harness, server: server, time: time)
        let sleepersWhileWaiting = time.sleeperCount
        let stateWhileWaiting = try await harness.owner.header(send.id).state

        // Act
        conditions.renewCredentials()
        await time.settle()
        let rowAfterRenewal = try await harness.owner.header(send.id)
        await engine.stop()

        // Assert
        #expect(whileWaiting == RetryReading(attempts: 0, requests: 1, nextRetry: nil))
        #expect(sleepersWhileWaiting == 0)
        #expect(stateWhileWaiting == .pending)
        #expect(rowAfterRenewal == .noRow)
        #expect(await server.timeline == ["after refresh"])
        #expect(await server.requests(of: .send).count == 2)
    }

    /// A server that refuses connections while the path stays satisfied is retried after the profile's backoff, 2 then
    /// 4 s, never at once, and the waits are not counted, so the send never gives up; it is delivered once the server
    /// answers (backbone 4.6 `waitForConnectivity`).
    @Test func refusedConnectionsOnASatisfiedPathWaitTheBackoffUncounted() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.refuseConnection, .refuseConnection])
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "once reachable", txnId: .generate()))
        _ = try await harness.insert(send)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let first = RetryPolicy.backoff(profile: .userVisible, attempt: .first, jitter: .none)
        let second = RetryPolicy.backoff(profile: .userVisible, attempt: RetryAttempt.first.next, jitter: .none)
        let afterTheFirstRefusal = try await RetryReading.read(send, harness: harness, server: server, time: time)

        // Act
        await time.advance(by: first)
        await time.settle()
        let afterTheSecondRefusal = try await RetryReading.read(send, harness: harness, server: server, time: time)
        await time.advance(by: second - .nanoseconds(1))
        await time.settle()
        let requestsJustBeforeTheThird = await server.requests(of: .send).count
        await time.advance(by: .nanoseconds(1))
        await time.settle()
        let row = try await harness.owner.header(send.id)
        await engine.stop()

        // Assert
        #expect(afterTheFirstRefusal == RetryReading(attempts: 0, requests: 1, nextRetry: first))
        #expect(afterTheSecondRefusal == RetryReading(attempts: 0, requests: 2, nextRetry: second))
        #expect(requestsJustBeforeTheThird == 2)
        #expect(row == .noRow)
        #expect(await server.timeline == ["once reachable"])
        #expect(await server.requests(of: .send).count == 3)
    }

    /// A send waiting its uncounted pause after refused connections goes at once when the Mac wakes, and its pace starts
    /// again (L-2). The engine's start resets attempts at 0 s, so the wake comes a minute later: refused at 0, 2, 6, 14,
    /// 30 and 62 s, the send waits 60 s; the wake at 62 s sends it at once and the refusal after that waits 2 s. A change
    /// of the network's interface at the same moment, within 60 s of the wake, sends nothing. The refusal at 64 s waits
    /// 4 s, and the send after it is delivered.
    @Test func aWakeEndsTheConnectionPauseOnceAMinuteAndThePaceStartsAgain() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, Array(repeating: .refuseConnection, count: 8))
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "after the wake", txnId: .generate()))
        _ = try await harness.insert(send)
        let engine = harness.engine()
        let inTheMinutePause = try await Self.refuseForAMinute(send, engine: engine, harness: harness, server: server, time: time)

        // Act
        harness.conditions.wake()
        await time.settle()
        let afterTheWake = try await RetryReading.read(send, harness: harness, server: server, time: time)
        harness.conditions.networkChanged()
        await time.settle()
        let afterTheChange = await server.requests(of: .send).count
        await time.advance(by: .seconds(2))
        await time.settle()
        let afterThePause = await server.requests(of: .send).count
        await time.advance(by: .seconds(4) - .nanoseconds(1))
        await time.settle()
        let justBeforeTheNextPauseEnds = await server.requests(of: .send).count
        await time.advance(by: .nanoseconds(1))
        await time.settle()
        let row = try await harness.owner.header(send.id)
        await engine.stop()

        // Assert
        #expect(inTheMinutePause == RetryReading(attempts: 0, requests: 6, nextRetry: .seconds(60)))
        #expect(afterTheWake == RetryReading(attempts: 0, requests: 7, nextRetry: .seconds(2)))
        #expect(afterTheChange == 7)
        #expect(afterThePause == 8)
        #expect(justBeforeTheNextPauseEnds == 8)
        #expect(row == .noRow)
        #expect(await server.requests(of: .send).count == 9)
    }

    /// A change of the network's interface (a VPN connecting) ends the connection pause as a wake does: in the 60 s
    /// pause at 62 s, the change sends the message at once, and it is delivered with the clock still at 62 s.
    @Test func aNetworkChangeEndsTheConnectionPause() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, Array(repeating: .refuseConnection, count: 6))
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "over the VPN", txnId: .generate()))
        _ = try await harness.insert(send)
        let engine = harness.engine()
        let inTheMinutePause = try await Self.refuseForAMinute(send, engine: engine, harness: harness, server: server, time: time)

        // Act
        harness.conditions.networkChanged()
        await time.settle()
        let row = try await harness.owner.header(send.id)
        await engine.stop()

        // Assert
        #expect(inTheMinutePause == RetryReading(attempts: 0, requests: 6, nextRetry: .seconds(60)))
        #expect(row == .noRow)
        #expect(await server.requests(of: .send).count == 7)
        #expect(time.continuous.now.offset == .seconds(62))
    }

    /// The person asking for an intent now (Create Identity pressed while the identity's setup sits out its backoff
    /// after server errors) ends that intent's retry delay at once: a send that four server errors left waiting its
    /// fourth pause is sent again with the clock where it was, and delivered.
    @Test func aRetryAskedForNowEndsThatIntentsBackoffAtOnce() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, Array(repeating: .failBeforeDelivery(.serverTransient), count: 4))
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "asked for now", txnId: .generate()))
        _ = try await harness.insert(send)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        while await server.requests(of: .send).count < 4, let next = time.nextDeadline?.after {
            await time.advance(by: next)
            await time.settle()
        }
        let waiting = try await RetryReading.read(send, harness: harness, server: server, time: time)
        let at = time.continuous.now.offset

        // Act
        harness.conditions.retryNow(send.id)
        await time.settle()
        let row = try await harness.owner.header(send.id)
        await engine.stop()

        // Assert
        #expect(waiting.requests == 4 && (waiting.nextRetry ?? .zero) > .zero, "\(waiting)")
        #expect(row == .noRow)
        #expect(await server.requests(of: .send).count == 5)
        #expect(time.continuous.now.offset == at)
    }

    /// Runs `engine` and moves the clock through the pauses of six refused connections, 2, 4, 8, 16 and
    /// 32 s, to 62 s, where the send waits its sixth pause; returns the reading there.
    static func refuseForAMinute(
        _ send: NewIntent<SendKind>, engine: IntentEngine, harness: EngineHarness, server: FakeServer, time: ManualTimeSource
    ) async throws -> RetryReading {
        _ = try await engine.runUntilQuiescent()
        for pause in [2, 4, 8, 16, 32] {
            await time.advance(by: .seconds(pause))
            await time.settle()
        }
        return try await RetryReading.read(send, harness: harness, server: server, time: time)
    }

    /// A `mustSucceedFirst` dependent of an intent that fails for good parks with `dependencyFailed` and never
    /// runs (DC 5.1).
    @Test func mustSucceedFirstDependentParksWhenItsDependencyFails() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.createRoom, [.reject("M_FORBIDDEN")])
        let harness = try EngineHarness(
            owner: try await fixture.owner(), server: server, time: ManualTimeSource().timeSource)
        let create = newIntent(CreateRoomKind.self, KeyPayload(key: "dm"))
        let message = newIntent(
            SendKind.self, SendPayload(room: try TestRooms.r(), body: "first message", txnId: .generate()),
            dependencies: [IntentDependency(target: create.id, kind: .mustSucceedFirst)])
        _ = try await harness.insert(create)
        _ = try await harness.insert(message)
        let engine = harness.engine()
        let watch = await engine.watch(message.id)

        // Act
        _ = try await engine.runUntilQuiescent()
        let outcome = watch.settled
        await engine.stop()

        // Assert
        #expect(outcome == .parked(.dependencyFailed(create.id)))
        #expect(try await harness.owner.header(create.id).state == .failed)
        #expect(await server.requests(of: .send).isEmpty)
    }

    /// A `mustAttemptFirst` dependent runs once its dependency completed one attempt, even though the dependency
    /// keeps retrying, so a slow remote server never blocks it (C31).
    @Test func mustAttemptFirstDependentRunsAfterOneFailedAttempt() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.createRoom, [.failBeforeDelivery(.serverTransient)])
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let slow = newIntent(CreateRoomKind.self, KeyPayload(key: "slow"))
        let message = newIntent(
            SendKind.self, SendPayload(room: try TestRooms.r(), body: "not blocked", txnId: .generate()),
            dependencies: [IntentDependency(target: slow.id, kind: .mustAttemptFirst)])
        _ = try await harness.insert(slow)
        _ = try await harness.insert(message)
        let engine = harness.engine()

        // Act
        _ = try await engine.runUntilQuiescent()
        let slowRow = try await harness.owner.header(slow.id)
        let messageRow = try await harness.owner.header(message.id)
        let sleepers = time.sleeperCount
        await engine.stop()

        // Assert
        #expect(await server.timeline == ["not blocked"])
        #expect(messageRow == .noRow)
        #expect(slowRow.state == .pending)
        #expect(slowRow.attempts == 1)
        #expect(sleepers == 1)
        #expect(await server.rooms.isEmpty)
    }

    /// Cancelling an item that has no frozen bytes, while it waits offline at its freeze step, deletes it and resolves a
    /// watch registered before the cancel `cancelled`; once the path is up its `mustSucceedFirst` dependent parks
    /// `dependencyFailed` and nothing is sent (backbone 4.4, DC 12.7).
    @Test func cancelAtTheFreezeStepResolvesAWatchCancelledAndParksTheDependent() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let conditions = TestConditions(path: .unsatisfied)
        let harness = try EngineHarness(
            owner: try await fixture.owner(), server: server, conditions: conditions, time: time.timeSource)
        let room = try TestRooms.r()
        let item = newIntent(SendKind.self, SendPayload(room: room, body: "never", txnId: .generate()))
        let reaction = newIntent(
            SendKind.self, SendPayload(room: try TestRooms.s(), body: "reaction", txnId: .generate()),
            dependencies: [IntentDependency(target: item.id, kind: .mustSucceedFirst)])
        _ = try await harness.insert(item)
        _ = try await harness.insert(reaction)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let stepWhileOffline = try await harness.owner.header(item.id).step
        let watch = await engine.watch(item.id)
        let reactionWatch = await engine.watch(reaction.id)
        let beforeTheCancel = watch.settled

        // Act
        let cancel = try await engine.cancel(item.id)
        let outcome = watch.settled
        conditions.setPath(.satisfied)
        await time.settle()
        let reactionOutcome = reactionWatch.settled
        await engine.stop()

        // Assert
        #expect(stepWhileOffline == SendStep.freeze.rawValue)
        #expect(beforeTheCancel == nil)
        #expect(cancel == .cancelled)
        #expect(outcome == .cancelled)
        #expect(reactionOutcome == .parked(.dependencyFailed(item.id)))
        #expect(try await harness.owner.header(item.id) == .noRow)
        #expect(try await harness.owner.header(reaction.id).state == .parked)
        #expect(await server.requests.isEmpty)
    }

    /// Takes the path down and up again, and returns once the engine is quiescent.
    private static func flap(_ conditions: TestConditions, time: ManualTimeSource) async {
        conditions.setPath(.unsatisfied)
        conditions.setPath(.satisfied)
        await time.settle()
    }
}

/// An intent's attempts, the send requests the server saw and how far off the next timer is, read together once the
/// engine is quiescent.
struct RetryReading: Equatable {
    /// The intent's stored attempts.
    let attempts: Int64?
    /// The send requests so far.
    let requests: Int
    /// The advance that wakes the earliest sleeper of the test's clocks, absent when nothing sleeps.
    let nextRetry: Duration?

    /// The reading for `send` now.
    static func read(
        _ send: NewIntent<SendKind>, harness: EngineHarness, server: FakeServer, time: ManualTimeSource
    ) async throws -> RetryReading {
        RetryReading(
            attempts: try await harness.owner.header(send.id).attempts, requests: await server.requests(of: .send).count,
            nextRetry: time.nextDeadline?.after)
    }
}
