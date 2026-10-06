import FabricCore
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import Testing

/// The reconciler as the owner runs it (PN 1.8.3 triggers, 1.3.2 teardown): its loop presents a committed decision
/// after the 50 ms coalescing without anyone calling a pass, and the yielding owner's bounded last pass adds what is
/// still pending with its sound, so the next owner inherits nothing.
@Suite(.scratchDirectory)
struct ReconcilerLoopTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")

    /// A decision committed while the loop runs is added once the change feed's wakeup has been coalesced for 50 ms.
    @Test func runLoopPresentsACommittedDecisionWithoutAnExplicitPass() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let reconciler = fixture.reconciler
        let loop = Task { try await reconciler.run() }
        _ = await fixture.time.waitForSleepers(1, on: .suspending)

        // Act
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        _ = await fixture.time.waitForSleepers(1, on: .continuous)
        fixture.time.continuous.advance(by: PresentationReconciler.coalescing)
        await fixture.presenter.addsReached(1)
        loop.cancel()
        _ = await loop.result
        let identifier = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        let state = try fixture.center.state()

        // Assert
        #expect(state.adds.map(\.request.identifier) == [identifier])
        #expect(state.adds.first?.request.sound == .standard)
        #expect(try await fixture.row(identifier)?.state == .delivered)
        await fixture.release()
    }

    /// After the loop is cancelled, the last pass adds the pending row with its sound and records it, and the next
    /// owner's first pass adds nothing.
    @Test func yieldingOwnersFinalPassLeavesNothingPendingForTheNextOwner() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        let identifier = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)

        // Act
        await fixture.reconciler.finalPass()
        let next = try await fixture.reopened()
        let inherited = try await next.reconciler.pass()
        let adds = try next.center.state().adds(of: identifier)

        // Assert
        #expect(adds.count == 1)
        #expect(adds.first?.request.sound == .standard)
        #expect(inherited.added.isEmpty)
        #expect(try await next.row(identifier)?.state == .delivered)
        await next.release()
    }
}
