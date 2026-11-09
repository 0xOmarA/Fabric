import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
@testable import FabricWork
import Testing

/// Storage trouble while an intent awaits observation (backbone 5.2, 4.6; DC 5.2, 5.4): the local backoff of
/// observation checks, of the deadline's read-back and of the engine's own scheduling snapshot. Every engine runs on a
/// manual clock and is asserted once it is quiescent; the join's profile is `userVisible`, so its local backoffs are
/// 2 s, 4 s, 8 s and so on with no jitter (`EngineHarness`).
@Suite(.scratchDirectory) struct ObservationRetryTests {
    /// Each check that hits storage trouble waits one local attempt longer before the next: the first check fails with
    /// `busy` and its retry timer waits 2 s, the check after it fails too and its timer waits 4 s. An engine that
    /// retried every check at the first attempt would read a store in trouble every 2 s until the deadline.
    @Test func checksThatKeepHittingStorageTroubleBackOffFurther() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let script = CheckScript(checks: [.busy, .busy])
        let harness = try await Self.harness(fixture, server: server, script: script, time: time)
        let join = newIntent(HookedCheckJoinKind.self, RoomPayload(room: try TestRooms.r()))
        _ = try await harness.insert(join)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let firstLabel = time.sleepers.first?.label
        let firstRetry = time.nextDeadline?.after

        // Act
        await time.advance(by: .seconds(2))
        let secondLabel = time.sleepers.first?.label
        let secondRetry = time.nextDeadline?.after
        let checks = script.checks
        let state = try await harness.owner.header(join.id).state
        await engine.stop()

        // Assert
        #expect(firstLabel == Self.checkRetrySleeper)
        #expect(firstRetry == .seconds(2))
        #expect(secondLabel == Self.checkRetrySleeper)
        #expect(secondRetry == .seconds(4))
        #expect(checks == 2)
        #expect(state == .awaitingObservation)
    }

    /// A matching commit during a check's backoff runs a check at once, and that check replaces the retry: the first
    /// check fails with `busy`, a membership change of the room commits before the 2 s backoff ends and is checked
    /// at once (not yet), and moving the clock past the old timer adds no third check. An engine that kept the
    /// replaced retry would check again at 2 s for nothing.
    @Test func matchingCommitDuringACheckBackoffReplacesTheRetry() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let room = try TestRooms.r()
        let script = CheckScript(checks: [.busy])
        let harness = try await Self.harness(fixture, server: server, script: script, time: time)
        let join = newIntent(HookedCheckJoinKind.self, RoomPayload(room: room))
        _ = try await harness.insert(join)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let checksBeforeTheCommit = script.checks

        // Act
        try await Self.commitMembershipChange(of: room, through: harness.owner)
        await time.settle()
        let checksAtTheCommit = script.checks
        let sleepersAtTheCommit = time.sleepers.map(\.label)
        await time.advance(by: .seconds(2))
        let checksPastTheOldTimer = script.checks
        await engine.stop()

        // Assert
        #expect(checksBeforeTheCommit == 1)
        #expect(checksAtTheCommit == 2)
        #expect(sleepersAtTheCommit == ["work.intent.observationDeadline"])
        #expect(checksPastTheOldTimer == 2)
        #expect(try await harness.owner.header(join.id).state == .awaitingObservation)
    }

    /// A check that reads starts the local attempts over: the first check fails with `busy`, the retried check at 2 s
    /// reads (not yet), and the check a later commit starts fails again, so its backoff is the first one again (2 s).
    /// An engine that kept counting from the earlier trouble would wait 4 s.
    @Test func checkThatReadsStartsTheBackoffOver() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let room = try TestRooms.r()
        let script = CheckScript(checks: [.busy, nil, .busy])
        let harness = try await Self.harness(fixture, server: server, script: script, time: time)
        let join = newIntent(HookedCheckJoinKind.self, RoomPayload(room: room))
        _ = try await harness.insert(join)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        await time.advance(by: .seconds(2))
        let checksAfterTheRetry = script.checks

        // Act
        try await Self.commitMembershipChange(of: room, through: harness.owner)
        await time.settle()
        let retry = time.nextDeadline
        let label = time.sleepers.first?.label
        let checks = script.checks
        await engine.stop()

        // Assert
        #expect(checksAfterTheRetry == 2)
        #expect(checks == 3)
        #expect(label == Self.checkRetrySleeper)
        #expect(retry?.after == .seconds(2))
    }

    /// An intent keeps one check retry timer: the first check fails with `busy`, a commit's check during the 2 s
    /// backoff fails too and starts a 4 s retry, and the replaced 2 s timer is gone, its task ended and its sleeper
    /// with it. An engine that left the replaced timer sleeping would hold one more task per failed check until each
    /// backoff ran out.
    @Test func replacedCheckRetryTimerEnds() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let room = try TestRooms.r()
        let script = CheckScript(checks: [.busy, .busy])
        let harness = try await Self.harness(fixture, server: server, script: script, time: time)
        let join = newIntent(HookedCheckJoinKind.self, RoomPayload(room: room))
        _ = try await harness.insert(join)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let timersBeforeTheCommit = Self.liveCheckRetryTimers(time)

        // Act
        try await Self.commitMembershipChange(of: room, through: harness.owner)
        await time.settle()
        let timers = Self.liveCheckRetryTimers(time)
        let retrySleepers = time.sleepers.filter { $0.label == Self.checkRetrySleeper }.count
        let retry = time.nextDeadline?.after
        let checks = script.checks
        await engine.stop()

        // Assert
        #expect(timersBeforeTheCommit == 1)
        #expect(checks == 2)
        #expect(timers == 1)
        #expect(retrySleepers == 1)
        #expect(retry == .seconds(4))
    }

    /// A scheduling snapshot that cannot be read is read again after its backoff (backbone 5.2; DC 5.2): the effect is
    /// in the store, the first check fails with `busy`, and when its 2 s backoff ends the scheduling snapshot that
    /// would run the owed check fails with `busy` too. The engine reads again after the `mustSucceed` first backoff
    /// (2 s) and the owed check observes the effect. An engine that waited for the next event leaves the join
    /// awaiting observation until its 30 s read-back, or for good on a clock that never reaches it.
    @Test func schedulingSnapshotThatCannotBeReadIsReadAgainAfterItsBackoff() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let room = try TestRooms.r()
        let script = CheckScript(checks: [.busy])
        let harness = try await Self.harness(fixture, server: server, script: script, time: time)
        try await harness.owner.write { txn throws(StoreFailure) in
            try TestEffects.record(TestEffects.joined(room), room: room, in: &txn)
        }
        let join = newIntent(HookedCheckJoinKind.self, RoomPayload(room: room))
        _ = try await harness.insert(join)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        script.failNextScheduling(with: .busy)
        await time.advance(by: .seconds(2))
        let stateAtTheFailedRead = try await harness.owner.header(join.id).state
        let sleepersAtTheFailedRead = time.sleepers.map(\.label)
        let retry = time.nextDeadline?.after

        // Act
        await time.advance(by: .seconds(2))
        let row = try await harness.owner.header(join.id)
        let checks = script.checks
        await engine.stop()

        // Assert
        #expect(script.schedulingFailures == 1)
        #expect(stateAtTheFailedRead == .awaitingObservation)
        #expect(sleepersAtTheFailedRead == ["work.engine.schedulingRetry.deadline", "work.intent.observationDeadline"])
        #expect(retry == .seconds(2))
        #expect(row == .noRow)
        #expect(checks == 2)
        #expect(await server.requests.map(\.operation) == [.join])
    }

    /// The deadline's read-back that hits storage trouble reads back again after its backoff (backbone 5.2, 4.4): the
    /// sealing key is unavailable to the engine's snapshots at the 30 s deadline, so the read-back cannot read the
    /// join's payload and waits 2 s; with the key back it reads back, the server reports the user joined, and the
    /// join succeeds with one read-back request. An engine that treated the read-back's trouble like a step's would
    /// start a new observation round with a new 30 s deadline instead.
    @Test func readBackThatHitsStorageTroubleReadsBackAgainAfterItsBackoff() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let keys = SwitchableKeys()
        let harness = try EngineHarness(
            owner: try await fixture.owner(readerKeys: keys), server: server, time: time.timeSource)
        let join = newIntent(JoinKind.self, RoomPayload(room: try TestRooms.r()))
        _ = try await harness.insert(join)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        keys.lock()
        await time.advance(by: JoinKind.deadline)
        let stateAfterTrouble = try await harness.owner.header(join.id).state
        let sleepersAfterTrouble = time.sleepers.map(\.label)
        let retry = time.nextDeadline?.after
        let requestsAfterTrouble = await server.requests.map(\.operation)
        keys.unlock()

        // Act
        await time.advance(by: .seconds(2))
        let row = try await harness.owner.header(join.id)
        let sleepers = time.sleeperCount
        await engine.stop()

        // Assert
        #expect(stateAfterTrouble == .awaitingObservation)
        #expect(sleepersAfterTrouble == ["work.intent.retryTimer"])
        #expect(retry == .seconds(2))
        #expect(requestsAfterTrouble == [.join])
        #expect(row == .noRow)
        #expect(sleepers == 0)
        #expect(await server.requests.map(\.operation) == [.join, .readMembership])
    }

    /// The read-back starts at the first local attempt whatever trouble the checks before it met: with the sealing key
    /// unavailable, a commit's check and every retry after it fail (2 s, 4 s, 8 s, 16 s), so the fifth local attempt
    /// would be next when the 30 s deadline comes; the read-back fails too and waits the first backoff, 2 s, not the
    /// fifth (32 s), and the check retry due at 30 s is gone.
    @Test func readBackStartsAtTheFirstLocalAttempt() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let keys = SwitchableKeys()
        let room = try TestRooms.r()
        let harness = try EngineHarness(
            owner: try await fixture.owner(readerKeys: keys), server: server, time: time.timeSource)
        let join = newIntent(JoinKind.self, RoomPayload(room: room))
        _ = try await harness.insert(join)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        keys.lock()
        try await Self.commitMembershipChange(of: room, through: harness.owner)
        await time.settle()
        let firstLabel = time.sleepers.first?.label
        let firstRetry = time.nextDeadline?.after

        // Act
        await time.advance(by: JoinKind.deadline)
        let sleepers = time.sleepers.map(\.label)
        let retry = time.nextDeadline?.after
        let state = try await harness.owner.header(join.id).state
        await engine.stop()

        // Assert
        #expect(firstLabel == Self.checkRetrySleeper)
        #expect(firstRetry == .seconds(2))
        #expect(sleepers == ["work.intent.retryTimer"])
        #expect(retry == .seconds(2))
        #expect(state == .awaitingObservation)
        #expect(await server.requests.map(\.operation) == [.join])
    }

    /// The label of a check retry timer's sleeper (`IntentEngine.retryCheck`).
    static let checkRetrySleeper = "work.intent.checkRetryTimer.deadline"

    /// A harness whose join kind's checks and scheduling snapshots follow `script`, on `time`.
    static func harness(
        _ fixture: WorkFixture, server: FakeServer, script: CheckScript, time: ManualTimeSource
    ) async throws -> EngineHarness {
        var kinds = try TestRegistry.kinds(server: server)
        try kinds.register(HookedCheckJoinKind(join: JoinKind(server: server), hook: script))
        return EngineHarness(
            owner: try await fixture.owner(), kinds: kinds, conditions: TestConditions(), time: time.timeSource)
    }

    /// Commits a change of `room`'s membership that is not the join's effect: it matches the join's watch, so the engine
    /// checks the join, which finds it not observed yet.
    static func commitMembershipChange(of room: RoomId, through owner: Owner) async throws {
        try await owner.write { txn throws(StoreFailure) in
            try TestEffects.record("membershipChanged:\(room.rawValue)", room: room, in: &txn)
        }
    }

    /// The check retry timer tasks alive now, busy or parked.
    static func liveCheckRetryTimers(_ time: ManualTimeSource) -> Int {
        let snapshot = time.activity.snapshot
        let labels = (snapshot?.running ?? []) + (snapshot?.parked ?? [])
        return labels.filter { $0 == "work.intent.checkRetryTimer" }.count
    }
}
