import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// Observation, its deadline and handles (backbone 4.3 `Verification.observation`, 4.4; DC 5.4; C50 engine
/// part). Every engine runs on a manual clock and is asserted once it is quiescent; waits on outcomes are registered
/// with `watch(_:)` before the test acts.
@Suite(.scratchDirectory) struct ObservationTests {
    /// A join whose effect never appears in the store is decided by the read-back at its deadline: until then it
    /// awaits observation; at 30 s one read-back reports the user joined, and the intent succeeds.
    @Test func observationDeadlineFallsBackToReadBack() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let join = newIntent(JoinKind.self, RoomPayload(room: try TestRooms.r()))
        _ = try await harness.insert(join)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let beforeDeadline = try await harness.owner.header(join.id).state
        let deadline = time.nextDeadline?.after
        let sleepersBeforeDeadline = time.sleeperCount

        // Act
        await time.advance(by: JoinKind.deadline)
        let row = try await harness.owner.header(join.id)
        let sleepers = time.sleeperCount
        await engine.stop()

        // Assert
        #expect(beforeDeadline == .awaitingObservation)
        #expect(deadline == JoinKind.deadline)
        #expect(sleepersBeforeDeadline == 1)
        #expect(row == .noRow)
        #expect(sleepers == 0)
        #expect(await server.requests.map(\.operation) == [.join, .readMembership])
        #expect(await server.joined == ["!r:example.org"])
    }

    /// The server acknowledged a join whose effect did not take hold: at the deadline the read-back finds the
    /// user not joined, so the intent goes back to pending and sends the join again, which awaits observation
    /// with a new deadline (backbone 4.4 `readBack`).
    @Test func observationDeadlineWithAbsentEffectSendsTheJoinAgain() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.join, [.acknowledgeWithoutEffect])
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let join = newIntent(JoinKind.self, RoomPayload(room: try TestRooms.r()))
        _ = try await harness.insert(join)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let stateBeforeDeadline = try await harness.owner.header(join.id).state
        let sleepersBeforeDeadline = time.sleeperCount
        let joinedBeforeDeadline = await server.joined

        // Act
        await time.advance(by: JoinKind.deadline)
        let stateAfterDeadline = try await harness.owner.header(join.id).state
        let nextDeadline = time.nextDeadline?.after
        let sleepers = time.sleeperCount
        await engine.stop()

        // Assert
        #expect(stateBeforeDeadline == .awaitingObservation)
        #expect(sleepersBeforeDeadline == 1)
        #expect(joinedBeforeDeadline.isEmpty)
        #expect(await server.requests.map(\.operation) == [.join, .readMembership, .join])
        #expect(await server.joined == ["!r:example.org"])
        #expect(stateAfterDeadline == .awaitingObservation)
        #expect(sleepers == 1)
        #expect(nextDeadline == JoinKind.deadline)
    }

    /// A watch on a join, registered before the engine starts, resolves only once the store shows the join
    /// (read-after-write, C50): it is still open once the engine is quiescent with the intent awaiting observation,
    /// and the commit that marks the room's membership with the effect resolves it `succeeded` and removes the row.
    @Test func registeredWatchResolvesAtTheEffectCommit() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let room = try TestRooms.r()
        let join = newIntent(JoinKind.self, RoomPayload(room: room))
        _ = try await harness.insert(join)
        let engine = harness.engine()
        let watch = await engine.watch(join.id)
        _ = try await engine.runUntilQuiescent()
        let stateBeforeEffect = try await harness.owner.header(join.id).state
        let beforeEffect = watch.settled

        // Act
        try await harness.owner.write { txn throws(StoreFailure) in
            try TestEffects.record(TestEffects.joined(room), room: room, in: &txn)
        }
        await time.settle()
        let atTheCommit = watch.settled
        let row = try await harness.owner.header(join.id)
        await engine.stop()

        // Assert
        #expect(stateBeforeEffect == .awaitingObservation)
        #expect(beforeEffect == nil)
        #expect(atTheCommit == .succeeded)
        #expect(row == .noRow)
        #expect(await server.requests.map(\.operation) == [.join])
    }

    /// A commit that shows the awaited effect while an observation check is in flight, the check's snapshot taken
    /// before the commit, is checked once more after that check ends (DC 5.4): the engine reads the commit while the
    /// first check holds its snapshot, that check answers `notYet`, and a second check sees the effect, so the join
    /// succeeds with no clock moved. An engine that drops the commit's check because one was running leaves the join
    /// awaiting observation until its 30 s read-back, which on a clock nobody moves never comes (an invite whose
    /// history share failed hung there, `InviteHistoryShareRuntimeTests`).
    @Test func effectCommittedDuringACheckIsCheckedAgain() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let room = try TestRooms.r()
        let gate = ObservationGate(effect: TestEffects.joined(room))
        var kinds = try TestRegistry.kinds(server: server)
        try kinds.register(HeldCheckJoinKind(join: JoinKind(server: server), gate: gate))
        let harness = EngineHarness(owner: try await fixture.owner(), kinds: kinds, conditions: TestConditions(), time: time.timeSource)
        let join = newIntent(HeldCheckJoinKind.self, RoomPayload(room: room))
        _ = try await harness.insert(join)
        let engine = harness.engine()
        let started = Task { try await engine.runUntilQuiescent() }
        await gate.checkHeld()

        // Act
        try await harness.owner.write { txn throws(StoreFailure) in
            try TestEffects.record(TestEffects.joined(room), room: room, in: &txn)
        }
        await gate.reconciledWithEffect()
        gate.release()
        _ = try await started.value
        await time.settle()
        let row = try await harness.owner.header(join.id)
        let checks = gate.checks
        await engine.stop()

        // Assert
        #expect(row == .noRow)
        #expect(checks == 2)
        #expect(await server.requests.map(\.operation) == [.join])
    }

    /// A definitive rejection that the kind interprets as "already done" records success without waiting for
    /// observation (backbone 4.6 `permanent`).
    @Test func rejectionInterpretedAsAlreadyDoneSucceeds() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.join, [.reject("M_ALREADY_JOINED")])
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let join = newIntent(JoinKind.self, RoomPayload(room: try TestRooms.r()))
        _ = try await harness.insert(join)
        let engine = harness.engine()
        let watch = await engine.watch(join.id)

        // Act
        _ = try await engine.runUntilQuiescent()
        let outcome = watch.settled
        let sleepers = time.sleeperCount
        await engine.stop()

        // Assert
        #expect(outcome == .succeeded)
        #expect(sleepers == 0)
        #expect(try await harness.owner.header(join.id) == .noRow)
        #expect(await server.joined.isEmpty)
    }
}
