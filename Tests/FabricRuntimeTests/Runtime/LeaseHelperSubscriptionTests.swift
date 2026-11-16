import FabricAPI
@testable import FabricAccount
import FabricCore
import FabricE2EE
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// When a lease's helpers subscribe (EI 1.10; backbone 4.6, 9.1 "Agent idle wakeups"): the lease's first `/sync` asks
/// the server not to wait, so its commit can land before any helper's task has run, and none of the sources a helper
/// follows replays what it published before a subscription. A helper that subscribed inside its own task could miss the
/// lease's first commit or event: the refresh timer its first segment (it would then not refresh the token at half its
/// lifetime: in the idle system test the owner sent none of the window's four refreshes, in some runs and not others),
/// the custody mirror and the credential store a commit, the custody the mirror's state, and the work conditions a
/// path change, a wake or a new credential generation. A follower that subscribes and then reads its source's value can
/// find older changes queued behind that read, so it never steps back to one of them.
@Suite(.scratchDirectory)
struct LeaseHelperSubscriptionTests {
    /// The agent owns an account with a refresh token on a homeserver that never answers. Building the lease's helpers
    /// again, without running any of them, adds every subscription a helper follows: the refresh timer's to the lease's
    /// moments, four to the feed (the commit follower's, the commit poster's, the custody mirror's and the credential
    /// store's), the custody's to the mirror's state, the work conditions' and the recovery follower's to the process's
    /// conditions, and the work conditions' to the account's credential generations. So each exists before the lease
    /// starts its sync loop.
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
        #expect(built.processConditions == before.processConditions + 2)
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

    /// Generations only grow (EI 1.10). The work conditions subscribe to the account's generations and then read the one
    /// the store holds, so announcements queued between the two are no newer than that read. The store holds 7, the queue
    /// holds 6 and 7 (a refresh announced both before the read), and then 8 is announced: the conditions publish 7 and 8
    /// only, and end at 8. Adopting the queue would step the epoch back to 6 and up to 7 again, and that second 7 would
    /// wake every step waiting for credentials newer than 6 to retry with the token it already used.
    @Test
    func theWorkConditionsNeverStepBackToAnOlderCredentialGeneration() async throws {
        // Arrange
        let time = ManualTimeSource()
        let account = try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        let conditions = AccountWorkConditions(process: ProcessConditions(), generation: CredentialEpoch(0))
        let heard = HeardConditions()
        let events = conditions.events()
        let hearing = time.activity.root("test.heard") { await heard.follow(events) }
        let generations = TrackedStream<CredentialGeneration>.makeStream()
        generations.continuation.yield(try CredentialGeneration(6))
        generations.continuation.yield(try CredentialGeneration(7))
        let stored = StoredGeneration(generation: try CredentialGeneration(7))
        let next = try CredentialGeneration(8)

        // Act
        let following = time.activity.root("test.generations") { await conditions.follow(generations.stream, of: account, in: stored) }
        await time.settle()
        generations.continuation.yield(next)
        generations.continuation.finish()
        await following.value
        await time.settle()
        hearing.cancel()
        await hearing.value

        // Assert
        #expect(heard.all == [.credentials(CredentialEpoch(7)), .credentials(CredentialEpoch(8))])
        #expect(conditions.current().credentials == CredentialEpoch(8))
    }

    /// The custody reads the mirror's state at every change it hears and never takes the change for the state: a change
    /// queued before its first read is older than that read. The lease's mirror is writable, and a change saying it
    /// became unavailable was queued before the custody read it (the change back to writable is still on its way): the
    /// custody finds the mirror writable and stays writable. Adopting the queued change would step the custody back to
    /// unavailable while the mirror is writable, or, the other way round, let an encrypted send freeze while the mirror
    /// cannot be written.
    @Test
    func theCustodyNeverStepsBackToAMirrorStateQueuedBeforeItsRead() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        await time.settle()
        let lease = try #require(await runtime.coordinator.runtime(of: account.key))
        let owner = await lease.owner
        let mirrorState = await owner.mirror.state
        let custody = GateCustody(
            gate: IdentityGateObserver(readers: owner.readers, feed: owner.feed, time: time.timeSource), mirror: owner.mirror,
            initial: .unavailable(.interactionRequired))
        let states = TrackedStream<MirrorState>.makeStream()
        states.continuation.yield(.unavailable(.interactionRequired))

        // Act
        let following = time.activity.root("test.custody") { await custody.followMirror(states.stream) }
        await time.settle()
        let availability = custody.availability()
        states.continuation.finish()
        await following.value
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(mirrorState == .writable)
        #expect(availability == .writable)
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

/// A credential source whose store holds one generation.
private struct StoredGeneration: CredentialSource {
    /// The stored generation.
    let generation: CredentialGeneration

    /// A member's token at the stored generation.
    func current(for account: AccountKey) async -> CredentialRead {
        .token(AccessToken("unit-token"), generation, .member)
    }

    /// Never asked: the test sends no request.
    func tokenRejected(_ rejection: TokenRejection) async -> CredentialRecovery {
        .waitForOwner
    }

    /// A stream nothing announces on: the test hands the work conditions its own.
    func generationChanges(_ account: AccountKey) -> TrackedStream<CredentialGeneration> {
        TrackedStream<CredentialGeneration>.makeStream().stream
    }
}

/// The work condition changes a subscription heard, in order.
private final class HeardConditions: Sendable {
    /// The changes so far.
    private let state = Mutex<[WorkConditionEvent]>([])

    /// The changes so far.
    var all: [WorkConditionEvent] {
        state.withLock { $0 }
    }

    /// Records every change of `stream` until it ends or the task is cancelled.
    func follow(_ stream: TrackedStream<WorkConditionEvent>) async {
        for await event in stream {
            state.withLock { $0.append(event) }
        }
    }
}
