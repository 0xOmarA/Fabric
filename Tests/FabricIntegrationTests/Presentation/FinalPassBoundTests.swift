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

    /// The yielding owner's last pass adds what is pending and then waits for the center to list its adds before it
    /// returns (acceptance E8, 2026-11-13): macOS lists an add some time after it completes, and the next owner's first
    /// pass read the yielding owner's last notification, recorded delivered but not listed yet, as dismissed by the user
    /// and removed it.
    @Test func finalPassWaitsForTheCenterToListItsAdds() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])

        // Act
        await fixture.reconciler.finalPass()
        let waits = await fixture.presenter.listingWaits
        let adds = try fixture.center.state().adds

        // Assert
        #expect(adds.count == 1)
        #expect(waits == [1])
        await fixture.release()
    }

    /// While the delivered list is held, 999 ms of manual time leave the last pass running with its bound parked; the
    /// next millisecond fires the bound, which cancels the held listing, so `finalPass()` has returned by the time the
    /// clock is quiescent, without adding or recording, and the row stays pending for the next owner. The hold is never
    /// released and nothing else cancels the pass, so only the bound can have ended it: `finalPass()` runs as a tracked
    /// root and the held listing is a tracked wait, which makes quiescence after the advance mean "the last pass has
    /// returned, or is still parked at the hold".
    @Test func finalPassIsCutAtExactlyOneSecondOfManualTime() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        let hold = await fixture.presenter.holdNextListing()
        let reconciler = fixture.reconciler
        let returned = EventLatch()
        let finalPass = fixture.time.activity.root("test.finalPass") {
            await reconciler.finalPass()
            returned.open()
        }
        await hold.reached()
        await fixture.time.continuous.sleepers(atLeast: 1)

        // Act
        await fixture.time.advance(by: .milliseconds(999))
        let boundsParkedAt999Milliseconds = fixture.time.continuous.sleeperCount
        let returnedAt999Milliseconds = returned.isOpen
        await fixture.time.advance(by: .milliseconds(1))
        let boundsParkedAtOneSecond = fixture.time.continuous.sleeperCount
        let returnedAtOneSecond = returned.isOpen
        let adds = try fixture.center.state().adds
        let pending = try await fixture.presented().filter { $0.row.state == .pending }

        // Assert
        #expect(boundsParkedAt999Milliseconds == 1)
        #expect(!returnedAt999Milliseconds)
        #expect(boundsParkedAtOneSecond == 0)
        #expect(returnedAtOneSecond)
        #expect(adds.isEmpty)
        #expect(pending.count == 1)
        hold.release()
        await finalPass.value
        await fixture.release()
    }
}
