import FabricCore
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The yielding owner's last pass is bounded at 1 s of the owner's continuous clock (PN 1.8.3): `AccountRuntime`'s
/// teardown calls `PresentationReconciler.finalPass()`, whose bound runs on the `TimeSource` the owner built the
/// reconciler over, so a manual clock decides exactly when a hung pass is cut.
@Suite(.scratchDirectory, .scenarioAudit)
struct FinalPassBoundTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")

    /// While the delivered list is held, 999 ms of manual time leave the last pass running with its bound parked; the
    /// next millisecond fires the bound, which cancels the held listing, so the pass ends without adding or recording
    /// and the row stays pending for the next owner.
    @Test func finalPassIsCutAtExactlyOneSecondOfManualTime() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        let hold = await fixture.presenter.holdNextListing()
        let reconciler = fixture.reconciler
        let finalPass = Task { await reconciler.finalPass() }
        await hold.reached()
        await fixture.time.continuous.sleepers(atLeast: 1)

        // Act
        await fixture.time.advance(by: .milliseconds(999))
        let boundsParkedAt999Milliseconds = fixture.time.continuous.sleeperCount
        await fixture.time.advance(by: .milliseconds(1))
        let boundsParkedAtOneSecond = fixture.time.continuous.sleeperCount
        finalPass.cancel()
        await finalPass.value
        let adds = try fixture.center.state().adds
        let pending = try await fixture.presented().filter { $0.row.state == .pending }

        // Assert
        #expect(boundsParkedAt999Milliseconds == 1)
        #expect(boundsParkedAtOneSecond == 0)
        #expect(adds.isEmpty)
        #expect(pending.count == 1)
        await fixture.release()
    }
}
