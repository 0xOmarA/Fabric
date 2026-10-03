import FabricCore
import FabricStore
import FabricWork
import Synchronization
import Testing

/// Observation, its deadline and handles (backbone 4.3 `Verification.observation`, 4.4; DC 5.4; C50 engine
/// part).
struct ObservationTests {
    /// A join whose effect never appears in the store is decided by the read-back at its deadline: until then it
    /// awaits observation; at 30 s the server reports the user joined, and the intent succeeds.
    @Test func observationDeadlineFallsBackToReadBack() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        let clock = ManualClock()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: .manual(clock))
        let join = newIntent(JoinKind.self, RoomPayload(room: try TestRooms.r()))
        _ = try await harness.insert(join)
        let running = harness.startEngine()
        try await eventually("the join awaits observation with its deadline armed") {
            try await harness.owner.header(join.id).state == .awaitingObservation && clock.sleeperCount == 1
        }
        let beforeDeadline = try await harness.owner.header(join.id).state

        // Act
        clock.advance(by: JoinKind.deadline)
        try await eventually("the join settles") { try await harness.owner.header(join.id) == .noRow }
        await running.stop()

        // Assert
        #expect(beforeDeadline == .awaitingObservation)
        #expect(await server.requests(of: .join).count == 1)
        #expect(await server.joined == ["!r:example.org"])
    }

    /// A handle on a join resolves only once the store shows the join (read-after-write, C50): it is still open
    /// while the intent awaits observation, and resolves `succeeded` after a commit marks the room's membership
    /// with the effect.
    @Test func handleResolvesOnlyAfterTheStoreShowsTheEffect() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server)
        let room = try TestRooms.r()
        let join = newIntent(JoinKind.self, RoomPayload(room: room))
        _ = try await harness.insert(join)
        let running = harness.startEngine()
        let resolved = Mutex(false)
        let waiting = Task {
            let outcome = await running.engine.handle(for: join.id).outcome()
            resolved.withLock { $0 = true }
            return outcome
        }
        try await eventually("the join awaits observation") {
            try await harness.owner.header(join.id).state == .awaitingObservation
        }
        try await Task.sleep(for: .milliseconds(100))
        let resolvedBeforeEffect = resolved.withLock { $0 }

        // Act
        try await harness.owner.write { txn throws(StoreFailure) in
            try TestEffects.record(TestEffects.joined(room), room: room, in: &txn)
        }
        let outcome = await waiting.value
        await running.stop()

        // Assert
        #expect(resolvedBeforeEffect == false)
        #expect(outcome == .succeeded)
        #expect(try await harness.owner.header(join.id) == .noRow)
    }

    /// A definitive rejection that the kind interprets as "already done" records success without waiting for
    /// observation (backbone 4.6 `permanent`).
    @Test func rejectionInterpretedAsAlreadyDoneSucceeds() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.join, [.reject("M_ALREADY_JOINED")])
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server)
        let join = newIntent(JoinKind.self, RoomPayload(room: try TestRooms.r()))
        _ = try await harness.insert(join)
        let running = harness.startEngine()

        // Act
        let outcome = await running.engine.handle(for: join.id).outcome()
        await running.stop()

        // Assert
        #expect(outcome == .succeeded)
        #expect(try await harness.owner.header(join.id) == .noRow)
        #expect(await server.joined.isEmpty)
    }
}
