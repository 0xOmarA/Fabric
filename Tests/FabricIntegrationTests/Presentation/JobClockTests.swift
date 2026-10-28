import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The `now` of the owner's notification jobs is the injected continuous clock's reading (backbone 3.7, CR-W6-4): the
/// ledger judges a ring's time since receipt and the late-sound window as a transaction's `now` minus an earlier
/// receipt, so a deadline or a reconciler record committed after the process clock jumped (a machine sleep in a test
/// host) must begin at the jumped instant, never at the system clock behind it.
@Suite(.scratchDirectory, .scenarioAudit)
struct JobClockTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")

    /// A dismissal the reconciler learns after an hour of machine sleep is recorded at the moved instant.
    @Test func reconcilerRecordBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        try await fixture.reconciler.pass()
        try fixture.center.dismiss(try await fixture.identifier(of: try EventId("$m1"), in: Self.room))
        let start = fixture.time.timeSource.continuousNow
        await fixture.time.sleepMachine(for: .seconds(3_600))

        // Act
        let outcome = try await fixture.reconciler.pass()

        // Assert
        #expect(outcome.plan?.dismissals.count == 1)
        #expect(fixture.jobs.beginnings(of: PresentationReconciler.job).map { start.duration(to: $0) } == [.seconds(3_600)])
        await fixture.release()
    }

    /// Waits until `feed` has `count` subscribers, so a commit made next reaches the component that subscribed.
    private static func subscribers(_ count: Int, of feed: ChangeFeed) async throws {
        for _ in 0..<schedulerTurns where feed.subscriberCount < count {
            await Task.yield()
        }
        try #require(feed.subscriberCount >= count)
    }

    /// Waits for a commit of `job` on `subscription`.
    private static func commit(of job: JobName, on subscription: ChangeSubscription) async throws {
        for await _ in subscription.wakeups {
            let found = subscription.drain().contains { record in
                if case .job(job, _) = record.origin {
                    return true
                }
                return false
            }
            if found {
                return
            }
        }
        Issue.record("the feed ended before a commit of \(job)")
    }

    /// How many times a wait yields before it gives up.
    private static let schedulerTurns = 100_000
}
