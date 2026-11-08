import FabricAPI
@testable import FabricAccount
import FabricCore
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// When a lease's helpers subscribe (EI 1.10; backbone 4.6, 9.1 "Agent idle wakeups"): the lease's first `/sync` asks
/// the server not to wait, so its commit can land before any helper's task has run, and none of the sources a helper
/// follows replays what it published before a subscription. A helper that subscribed inside its own task could miss the
/// lease's first commit or event: the refresh timer its first segment (it would then not refresh the token at half its
/// lifetime: in the idle system test the owner sent none of the window's four refreshes, in some runs and not others),
/// the custody mirror and the credential store a commit, the custody the mirror's state, and the work conditions a
/// path change, a wake or a new credential generation.
@Suite(.scratchDirectory)
struct LeaseHelperSubscriptionTests {
    /// The agent owns an account with a refresh token on a homeserver that never answers. Building the lease's helpers
    /// again, without running any of them, adds every subscription a helper follows: the refresh timer's to the lease's
    /// moments, four to the feed (the commit follower's, the commit poster's, the custody mirror's and the credential
    /// store's), the custody's to the mirror's state, the work conditions' to the process's conditions and to the
    /// account's credential generations. So each exists before the lease starts its sync loop.
    @Test
    func buildingTheHelpersTakesEverySubscriptionTheyFollowBeforeAnyHelperRuns() async throws {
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
        #expect(built.commits == before.commits + 4)
        #expect(built.mirrorStates == before.mirrorStates + 1)
        #expect(built.processConditions == before.processConditions + 1)
        #expect(built.generations == before.generations + 1)
    }

    /// The agent owns an account whose store holds its credentials at generation 7, as after six refreshes. Once the
    /// lease settled, its work conditions' credential epoch is 7: the attach announced the generation while the lease
    /// was being built, before any helper subscribed, so only the work conditions' read of the generation after they
    /// subscribed brings it; an epoch left at the initial 0 would let a step that waits for new credentials resume on
    /// the first announcement of the generation it already used.
    @Test
    func theWorkConditionsStartFromTheStoredCredentialGeneration() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn(refresh: .issued(RefreshToken("unit-refresh")))
        let stored = try CredentialGeneration(7)
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in
            try txn.setLifecycle(.initialized)
            try CredentialsRecord.rotate(
                to: IssuedTokens(
                    access: AccessToken("unit-token"), refresh: .issued(RefreshToken("unit-refresh")), lifetime: .unstated,
                    issuedAt: .unknown(.notReportedByServer)),
                keeping: .notIssued, generation: stored, api: .legacy, schedule: .reactiveOnly, in: &txn)
        }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }

        // Act
        await recorder.waitForOwning()
        await time.settle()
        let lease = try #require(await runtime.coordinator.runtime(of: account.key))
        let epoch = await lease.owner.conditions.current().credentials
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(epoch == CredentialEpoch(7))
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

/// How many subscriptions the sources of a lease's helpers have.
private struct SubscriptionCounts {
    /// The subscriptions to the refresh timer's moments.
    let moments: Int
    /// The subscriptions to the change feed (latches included).
    let commits: Int
    /// The subscriptions to the custody mirror's state.
    let mirrorStates: Int
    /// The subscriptions to the process's conditions.
    let processConditions: Int
    /// The streams of the account's credential generations.
    let generations: Int

    /// The counts of `owner` now.
    init(of owner: OwnerParts) {
        moments = owner.refreshMoments.subscriberCount
        commits = owner.feed.subscriberCount
        mirrorStates = owner.mirror.stateSubscriberCount
        processConditions = owner.processConditions.subscriberCount
        generations = owner.environment.credentials.generationFollowerCount(of: owner.context.key)
    }
}
