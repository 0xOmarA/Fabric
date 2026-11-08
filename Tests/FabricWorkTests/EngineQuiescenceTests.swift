import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// The intent engine on a manual clock (backbone 3.7, 4.4; DC 5.2): `runUntilQuiescent()` returns once every intent
/// the engine could move has reached a wait, so the rows are asserted exactly with no polling and no real time, and
/// `watch(_:)` registers before the test acts.
@Suite(.scratchDirectory) struct EngineQuiescenceTests {
    /// Twelve sends in twelve rooms, more than the room-lane slots, all go out once and leave no live row by the time
    /// the engine is quiescent, with no timer left behind (the gating half of the handover budget's 2,900 intents).
    @Test func sendsInTwelveRoomsAllSucceedBeforeTheEngineIsQuiescent() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let sends = try (1...12).map { index in
            newIntent(
                SendKind.self, SendPayload(room: try RoomId("!q\(index):example.org"), body: "m\(index)", txnId: .generate()))
        }
        for send in sends {
            _ = try await harness.insert(send)
        }
        let engine = harness.engine()

        // Act
        let state = try await engine.runUntilQuiescent()
        let rows = try await harness.owner.allIntents()
        let delivered = await server.timeline
        await engine.stop()

        // Assert
        #expect(state == .waiting)
        #expect(rows.isEmpty)
        #expect(delivered.sorted() == sends.map(\.payload.body).sorted())
        #expect(time.sleeperCount == 0)
    }

    /// With two room-lane slots, six gated sends start two plans, which hold at the readiness gate when the engine is
    /// quiescent; once the engine is stopped no other plan starts, so opening the gate afterwards moves nothing and
    /// the four sends that never got a slot stay pending at their freeze step with no attempt counted.
    @Test func stoppedEngineStartsNoPlanBeyondTheTwoItHeld() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let gate = ReadinessGate()
        var kinds = IntentKindRegistry()
        try kinds.register(GatedSendKind(send: SendKind(server: server), gate: gate, freezes: StepCounter()))
        let harness = EngineHarness(
            owner: try await fixture.owner(), kinds: kinds, conditions: TestConditions(), time: time.timeSource)
        let sends = try (1...6).map { index in
            newIntent(
                GatedSendKind.self,
                SendPayload(room: try RoomId("!g\(index):example.org"), body: "g\(index)", txnId: .generate()))
        }
        for send in sends {
            _ = try await harness.insert(send)
        }
        let engine = harness.engine(limits: RemoteStepLimits(total: 8, roomLanes: 2, independent: 1, maintenance: 1))
        let held = try await engine.runUntilQuiescent()
        let heldAtGate = gate.waiterCount

        // Act
        await engine.stop()
        gate.open()
        await time.settle()
        let rows = try await harness.owner.allIntents()
        let requests = await server.requests(of: .send)

        // Assert
        #expect(held == .waiting)
        #expect(heldAtGate == 2)
        #expect(requests.count == 2)
        #expect(rows.count == 4)
        #expect(rows.allSatisfy { $0.state == .pending && $0.step == SendStep.freeze.rawValue && $0.attempts == 0 })
    }

    /// A send that fails transiently goes out again exactly when its backoff has passed on the engine's clock: not a
    /// nanosecond earlier, and the retry timer is the only sleeper meanwhile.
    @Test func failedSendGoesOutAgainAtExactlyItsBackoff() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.failBeforeDelivery(.serverTransient)])
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "again", txnId: .generate()))
        _ = try await harness.insert(send)
        let engine = harness.engine()
        let backoff = RetryPolicy.backoff(profile: .userVisible, attempt: .first, jitter: .none)
        _ = try await engine.runUntilQuiescent()
        let attemptsAfterFailure = try await harness.owner.header(send.id).attempts
        let timer = time.nextDeadline

        // Act
        await time.advance(by: backoff - .nanoseconds(1))
        let sendsBeforeTheDeadline = await server.requests(of: .send).count
        await time.advance(by: .nanoseconds(1))
        let sendsAtTheDeadline = await server.requests(of: .send).count
        let rows = try await harness.owner.allIntents()
        await engine.stop()

        // Assert
        #expect(attemptsAfterFailure == 1)
        #expect(timer?.after == backoff)
        #expect(sendsBeforeTheDeadline == 1)
        #expect(sendsAtTheDeadline == 2)
        #expect(rows.isEmpty)
        #expect(time.sleeperCount == 0)
    }

    /// A watch registered before the cancel resolves `cancelled`: the registration is in place when `watch` returns,
    /// so the outcome never depends on whether the waiter or the cancel came first, and it is absent until then.
    @Test func watchRegisteredBeforeTheCancelResolvesCancelled() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let time = ManualTimeSource()
        let harness = try EngineHarness(
            owner: try await fixture.owner(), server: FakeServer(), conditions: TestConditions(path: .unsatisfied),
            time: time.timeSource)
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "never", txnId: .generate()))
        _ = try await harness.insert(send)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let watch = await engine.watch(send.id)
        let beforeTheCancel = watch.settled

        // Act
        let cancel = try await engine.cancel(send.id)
        let outcome = await watch.outcome()
        await engine.stop()

        // Assert
        #expect(beforeTheCancel == nil)
        #expect(cancel == .cancelled)
        #expect(outcome == .cancelled)
    }

    /// A path that comes up after the engine was built but before its loop listens is seen when the loop starts: the
    /// conditions stream replays nothing, so an engine that kept the path it read when it was built would hold the send
    /// offline until the next path change. Here the send goes out once and leaves no row.
    @Test func pathThatComesUpBeforeTheLoopListensLetsTheWaitingSendGoOut() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let conditions = TestConditions(path: .unsatisfied)
        let harness = try EngineHarness(
            owner: try await fixture.owner(), server: server, conditions: conditions, time: time.timeSource)
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "online", txnId: .generate()))
        _ = try await harness.insert(send)
        let engine = harness.engine()
        conditions.setPath(.satisfied)

        // Act
        let state = try await engine.runUntilQuiescent()
        let row = try await harness.owner.header(send.id)
        await engine.stop()

        // Assert
        #expect(state == .waiting)
        #expect(row == .noRow)
        #expect(await server.timeline == ["online"])
        #expect(await server.requests(of: .send).count == 1)
    }

    /// A stopped engine hands out watches that are already resolved `engineStopped`, and its open watches resolve
    /// the same way when it stops.
    @Test func stoppingResolvesOpenWatchesAndLaterOnesEngineStopped() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let time = ManualTimeSource()
        let harness = try EngineHarness(
            owner: try await fixture.owner(), server: FakeServer(), conditions: TestConditions(path: .unsatisfied),
            time: time.timeSource)
        let send = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "held", txnId: .generate()))
        _ = try await harness.insert(send)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let open = await engine.watch(send.id)

        // Act
        await engine.stop()
        let later = await engine.watch(send.id)
        let afterStop = try await engine.runUntilQuiescent()

        // Assert
        #expect(await open.outcome() == .engineStopped)
        #expect(later.settled == .engineStopped)
        #expect(afterStop == .stopped(.cancelled))
    }

    /// Quiescence is refused where nothing can tell it: on the system clocks, which count no tracked task, and for a
    /// loop that `run()` started on a task no activity counts.
    @Test func quiescenceIsRefusedOnSystemClocksAndForAnUntrackedLoop() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let time = ManualTimeSource()
        let owner = try await fixture.owner()
        let onSystemClocks = try EngineHarness(owner: owner, server: FakeServer(), time: .system).engine()
        let tracked = try EngineHarness(owner: owner, server: FakeServer(), time: time.timeSource).engine()
        let subscribers = owner.feed.subscriberCount
        let untrackedLoop = Task { try await tracked.run() }
        _ = await owner.feed.subscribed(atLeast: subscribers + 1)

        // Act
        let systemRefusal = await Self.refusal { () throws(QuiescenceRefusal) in try await onSystemClocks.runUntilQuiescent() }
        let loopRefusal = await Self.refusal { () throws(QuiescenceRefusal) in try await tracked.runUntilQuiescent() }
        untrackedLoop.cancel()
        _ = await untrackedLoop.result

        // Assert
        #expect(systemRefusal == .untrackedTime)
        #expect(loopRefusal == .untrackedLoop)
    }

    /// The refusal `body` throws, absent when it returns.
    private static func refusal(_ body: () async throws(QuiescenceRefusal) -> EngineQuiescence) async
        -> QuiescenceRefusal?
    {
        do {
            _ = try await body()
            return nil
        } catch {
            return error
        }
    }
}
