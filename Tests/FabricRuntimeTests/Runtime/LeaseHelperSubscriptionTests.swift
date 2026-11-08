import FabricAPI
import FabricAccount
import FabricCore
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// When a lease's helpers subscribe (EI 1.10; backbone 9.1 "Agent idle wakeups"): the lease's first `/sync` asks the
/// server not to wait, so its commit can land before any helper's task has run. The commit follower turns that commit
/// into the refresh timer's `firstSegmentCommitted` moment, and the moments fan out only to subscriptions that exist
/// when they are published, so a timer that subscribed inside its own task could miss it. It would then wait for a path
/// change or a wake instead of refreshing the token at half its lifetime: in the idle system test the owner then sent
/// none of the window's four refreshes and armed no refresh deadline, in some runs and not others.
@Suite(.scratchDirectory)
struct LeaseHelperSubscriptionTests {
    /// The agent owns an account with a refresh token on a homeserver that never answers. Building the lease's helpers
    /// again, without running any of them, adds the refresh timer's subscription to the lease's moments and two
    /// subscriptions to the feed, the commit follower's and the commit poster's, so every subscription a helper needs
    /// exists before the lease starts its sync loop.
    @Test
    func buildingTheHelpersSubscribesTheRefreshTimerAndTheCommitFollowerBeforeAnyHelperRuns() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn(refresh: .issued(RefreshToken("unit-refresh")))
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        await time.settle()
        let lease = try #require(await runtime.coordinator.runtime(of: account.key))
        let owner = await lease.owner
        let before = SubscriptionCounts(of: owner)

        // Act
        let built = Self.countsWithHelpersBuilt(by: owner)
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(built.moments == before.moments + 1)
        #expect(built.commits == before.commits + 2)
    }

    /// The counts of `owner`'s subscriptions while a second set of its helpers is built and none of them has run; the
    /// set is released on return.
    private static func countsWithHelpersBuilt(by owner: OwnerParts) -> SubscriptionCounts {
        let helpers = owner.helpers(teardown: { _ in }, requested: { nil })
        let counts = SubscriptionCounts(of: owner)
        withExtendedLifetime(helpers) {}
        return counts
    }
}

/// How many subscriptions a lease's moments and feed have.
private struct SubscriptionCounts {
    /// The subscriptions to the refresh timer's moments.
    let moments: Int
    /// The subscriptions to the change feed.
    let commits: Int

    /// The counts of `owner` now.
    init(of owner: OwnerParts) {
        moments = owner.refreshMoments.subscriberCount
        commits = owner.feed.subscriberCount
    }
}
