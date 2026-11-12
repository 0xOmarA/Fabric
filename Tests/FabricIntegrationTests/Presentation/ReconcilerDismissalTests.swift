import FabricCore
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// Dismissals and builds (PN 1.8.3, 1.8.5): a notification the user removed is never presented again, whoever owns
/// the account next and whatever changes the event, and a new build inherits the previous build's delivered set
/// (W0-6 primary), or re-adds it silently when the delivered list is bound to the build (`codeIdentityBoundList`).
@Suite(.scratchDirectory, .scenarioAudit)
struct ReconcilerDismissalTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")

    /// R1-IC-05: a dismissed notification is recorded `dismissed` and stays removed through further passes, an edit,
    /// and a new owner of another role.
    @Test func dismissedRowIsNeverRepresented() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        try await fixture.reconciler.pass()
        let identifier = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        try fixture.center.dismiss(identifier)

        // Act
        let learned = try await fixture.reconciler.pass()
        try await fixture.reconciler.pass()
        try await fixture.sync(Self.room, [.edit("$e1", from: Self.bob, of: "$m1", "edited")])
        try await fixture.reconciler.pass()
        let next = try await fixture.reopened(role: .interface)
        try await next.reconciler.pass()
        let state = try next.center.state()

        // Assert
        #expect(learned.plan?.dismissals == [identifier])
        #expect(state.adds(of: identifier).count == 1)
        #expect(!state.isDelivered(identifier))
        #expect(try await next.row(identifier)?.state == .dismissed)
        await next.release()
    }

    /// A new owner whose first listings do not hold the previous owner's last notification yet (macOS lists an add some
    /// time after it completed: 2.5 s under load, acceptance E8 2026-11-13) records no dismissal and removes nothing; once
    /// the notification is listed it stays delivered. A notification that stays missing is a dismissal once 10 s of awake
    /// time have passed since the new owner first missed it, and not a nanosecond before.
    @Test func newOwnerWaitsBeforeTakingAnUnlistedNotificationForADismissal() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first"), .text("$m2", from: Self.bob, "second")])
        try await fixture.reconciler.pass()
        let late = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        let gone = try await fixture.identifier(of: try EventId("$m2"), in: Self.room)
        let next = try await fixture.reopened(role: .interface)
        await next.presenter.holdOffListing(late)
        await next.presenter.holdOffListing(gone)

        // Act
        let first = try await next.reconciler.pass()
        await next.presenter.list(late)
        let listed = try await next.reconciler.pass()
        await next.time.advance(by: .seconds(10) - .nanoseconds(1))
        let justBefore = try await next.reconciler.pass()
        await next.time.advance(by: .nanoseconds(1))
        let after = try await next.reconciler.pass()
        let state = try next.center.state()

        // Assert
        #expect(first.plan?.dismissals.isEmpty == true)
        #expect(first.plan?.removals.isEmpty == true)
        #expect(listed.plan?.dismissals.isEmpty == true)
        #expect(justBefore.plan?.dismissals.isEmpty == true)
        #expect(after.plan?.dismissals == [gone])
        #expect(state.isDelivered(late))
        #expect(try await next.row(late)?.state == .delivered)
        #expect(try await next.row(gone)?.state == .dismissed)
        await next.release()
    }

    /// W0-6 primary: a new build lists the previous build's notifications, so its first pass adds nothing and
    /// dismisses nothing, and it still withdraws them.
    @Test func buildChangeInheritsPreviousBuildsDeliveredSet() async throws {
        // Arrange
        let fixture = try await PosterFixture.make(build: BuildStamp(bytes: [1]))
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first"), .text("$m2", from: Self.bob, "second")])
        try await fixture.reconciler.pass()
        let first = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        let second = try await fixture.identifier(of: try EventId("$m2"), in: Self.room)
        let updated = try await fixture.reopened(build: BuildStamp(bytes: [2]))

        // Act
        let inherited = try await updated.reconciler.pass()
        try await updated.receipt(Self.room, at: try EventId("$m1"))
        let withdrawn = try await updated.reconciler.pass()
        let state = try updated.center.state()

        // Assert
        #expect(inherited.added.isEmpty)
        #expect(inherited.plan?.dismissals.isEmpty == true)
        #expect(withdrawn.plan?.removals == [first])
        #expect(state.isDelivered(second))
        #expect(state.adds(of: second).count == 1)
        #expect(try await updated.row(second)?.added?.build == [1])
        await updated.release()
    }

    /// W0-6 other outcome: a new build whose delivered list holds nothing of the previous build re-adds the previous
    /// build's delivered rows once, silently and passively, instead of recording dismissals.
    @Test func codeIdentityBoundListReaddsThePreviousBuildsRowsSilently() async throws {
        // Arrange
        let fixture = try await PosterFixture.make(build: BuildStamp(bytes: [1]))
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        try await fixture.reconciler.pass()
        let identifier = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        let updated = try await fixture.reopened(build: BuildStamp(bytes: [2]), list: .codeIdentityBoundList)

        // Act
        let relisted = try await updated.reconciler.pass()
        let after = try await updated.reconciler.pass()
        let adds = try updated.center.state().adds(of: identifier)

        // Assert
        #expect(relisted.added.map(\.identifier) == [identifier])
        #expect(relisted.plan?.dismissals.isEmpty == true)
        #expect(after.added.isEmpty)
        #expect(adds.map(\.build) == [BuildStamp(bytes: [1]), BuildStamp(bytes: [2])])
        #expect(adds.last?.request.sound == NotificationSound.none)
        #expect(adds.last?.request.interruption == .passive)
        #expect(try await updated.row(identifier)?.state == .delivered)
        #expect(try await updated.row(identifier)?.added?.build == [2])
        await updated.release()
    }

    /// A request the presenter refuses as invalid is rejected and the lane continues with the next row.
    @Test func refusedRequestIsRejectedAndTheLaneContinues() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$bad", from: Self.bob, "bad"), .text("$good", from: Self.bob, "good")])
        let bad = try await fixture.identifier(of: try EventId("$bad"), in: Self.room)
        let good = try await fixture.identifier(of: try EventId("$good"), in: Self.room)
        await fixture.presenter.refuse(bad)

        // Act
        let outcome = try await fixture.reconciler.pass()
        let badRow = try await fixture.row(bad)

        // Assert
        #expect(outcome.added.map(\.identifier) == [good])
        #expect(badRow?.state == .rejected)
        #expect(badRow?.reason == .presenterRejected)
        #expect(try await fixture.row(good)?.state == .delivered)
        await fixture.release()
    }
}
