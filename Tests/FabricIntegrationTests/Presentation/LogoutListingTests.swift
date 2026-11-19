import FabricCore
import FabricNotify
import FabricStrings
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// A sign-out leaves nothing of the account in Notification Centre although macOS lists an add some time after it
/// completes (N-4, audit once-and-order-3; 2.5 s under load, acceptance E8): the owner that is logging out waits for
/// the center to list its adds within the last pass's 1 s bound (`PresentationReconciler.awaitListingBeforeWipe()`),
/// and the logout's wipe, perhaps in the other process, lists again 1 s and 5 s after its removal (`NotificationWipe`).
/// The two processes are two presenters over one center, each leaving the late add out of its listing until macOS
/// lists it (`holdOffListing(_:)`).
@Suite(.scratchDirectory, .scenarioAudit)
struct LogoutListingTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")

    /// The owner's last notification is listed 300 ms after the logging-out owner starts waiting: the wait has not
    /// returned before, returns once it is listed, and the journal's wipe then finds the notification at its first
    /// listing and removes it.
    @Test func aLoggingOutOwnerWaitsUntilItsLastAddIsListed() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        let added = try await Self.addNotification(in: fixture)
        let journal = RecordingPresenter(center: fixture.center, build: BuildStamp(bytes: [1]), label: "journal")
        await fixture.presenter.holdOffListing(added)
        await journal.holdOffListing(added)
        let reconciler = fixture.reconciler
        let returned = EventLatch()
        let sleepers = fixture.time.continuous.sleeperCount
        let waiting = fixture.time.activity.root("test.listingBeforeWipe") {
            await reconciler.awaitListingBeforeWipe()
            returned.open()
        }
        await fixture.time.continuous.sleepers(atLeast: sleepers + 1)

        // Act
        await fixture.time.advance(by: .milliseconds(300))
        let returnedBeforeListing = returned.isOpen
        await fixture.presenter.list(added)
        await journal.list(added)
        await waiting.value
        let removed = await NotificationWipe(presenter: journal).removeDelivered(account: PosterFixture.account)
        let delivered = try fixture.center.state().delivered.map(\.request.identifier)

        // Assert
        #expect(!returnedBeforeListing)
        #expect(await fixture.presenter.listingWaits == [1])
        #expect(removed == .removed(1))
        #expect(!delivered.contains(added))
        await fixture.release()
    }

    /// macOS never lists the owner's last add: 999 ms of manual time leave the logging-out owner waiting, and the next
    /// millisecond ends the wait, so a logout is never held longer than the last pass would hold it. The wait runs as a
    /// tracked root and the unlisted add is a tracked wait, so the advance returns once the wait has returned or is
    /// parked again; the task is cancelled at the end only so that a wait with no bound ends the test instead of hanging.
    @Test func aLoggingOutOwnersWaitIsCutAtExactlyOneSecond() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        let added = try await Self.addNotification(in: fixture)
        await fixture.presenter.holdOffListing(added)
        let reconciler = fixture.reconciler
        let returned = EventLatch()
        let sleepers = fixture.time.continuous.sleeperCount
        let waiting = fixture.time.activity.root("test.listingBeforeWipe") {
            await reconciler.awaitListingBeforeWipe()
            returned.open()
        }
        await fixture.time.continuous.sleepers(atLeast: sleepers + 1)

        // Act
        await fixture.time.advance(by: .milliseconds(999))
        let returnedAt999Milliseconds = returned.isOpen
        await fixture.time.advance(by: .milliseconds(1))
        let returnedAtOneSecond = returned.isOpen

        // Assert
        #expect(!returnedAt999Milliseconds)
        #expect(returnedAtOneSecond)
        waiting.cancel()
        await waiting.value
        await fixture.release()
    }

    /// The audit's order: macOS lists the owner's last add 2 s after it completed, past the owner's 1 s wait, and the
    /// journal's wipe lists before that and removes nothing. Its listing at 1 s still misses it; its listing at 5 s
    /// removes it. The account's health notice, which no wipe touches, stays.
    @Test func theWipeRemovesANotificationMacOSListsAfterTheOwnersWait() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        let added = try await Self.addNotification(in: fixture)
        let notice = HealthNotice(scope: .account(PosterFixture.account), problem: try HealthProblemCode("posterStalled"), text: .agentPaused)
        try await fixture.presenter.add(try notice.request(renderer: NotificationTextRenderer(resolver: L10nResolver(translations: [:])), alerting: .alert))
        let health = try NotificationIdentifier.health(.account(PosterFixture.account))
        let journal = RecordingPresenter(center: fixture.center, build: BuildStamp(bytes: [1]), label: "journal")
        await journal.holdOffListing(added)
        let wipe = NotificationWipe(presenter: journal, relistingOn: fixture.time.timeSource)

        let sleepers = fixture.time.continuous.sleeperCount

        // Act
        let first = await wipe.removeDelivered(account: PosterFixture.account)
        await fixture.time.continuous.sleepers(atLeast: sleepers + 1)
        await fixture.time.advance(by: .seconds(1))
        let deliveredAtOneSecond = try fixture.center.state().delivered.map(\.request.identifier)
        await fixture.time.advance(by: .seconds(1))
        await journal.list(added)
        await fixture.time.advance(by: .seconds(3))
        let deliveredAtFiveSeconds = try fixture.center.state().delivered.map(\.request.identifier)

        // Assert
        #expect(first == .removed(0))
        #expect(deliveredAtOneSecond.contains(added))
        #expect(!deliveredAtFiveSeconds.contains(added))
        #expect(deliveredAtFiveSeconds.contains(health))
        await fixture.release()
    }

    /// Bob's message in a direct room, presented by one pass of the owner: the identifier of its notification.
    static func addNotification(in fixture: PosterFixture) async throws -> NotificationIdentifier {
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        try await fixture.reconciler.pass()
        return try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
    }
}
