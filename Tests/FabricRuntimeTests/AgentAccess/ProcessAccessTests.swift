import FabricAPI
import FabricAccount
import FabricCore
import FabricNotify
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// `ProcessAccess` (agent access 2.6, CR-W12-53): readers and inboxes from the newest episode, and a request sender only
/// while an episode runs, so a directory read in `serving(.onDemand)` waits for the episode its demand starts (and the
/// call's deadline ends the wait) instead of using a coordinator no lease refreshes.
@Suite(.scratchDirectory)
struct ProcessAccessTests {
    /// With the app holding `app.lock`, the on-demand episode (idle with an empty scope, then demanded for the account)
    /// acquires nothing (the account goes from `outOfScope` to `lowerPriority`, never `acquiring`, and the coordinator
    /// holds no runtime of it) and yet vends that account's request sender, the episode's own, so a directory read in
    /// `serving(.onDemand)` runs while the app owns.
    @Test func onDemandEpisodeVendsASenderWhileTheAppOwns() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make(role: .agent)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        guard case .acquired(let appLock) = await RoleLock.acquireApp(unit.paths, retryFor: .zero, time: unit.environment.time) else {
            Issue.record("the test could not take app.lock as the app")
            return
        }
        let spareServer = unit.spareServer()
        let spare = try unit.spareRuntime(spareServer: spareServer)
        let episode = try unit.processRuntime()
        let access = ProcessAccess(initial: spare)
        let recorder = OwnershipRecorder(episode.coordinator, account: account.key)
        await episode.apply(OwnershipPlan(scope: .only([]), posting: .silent))
        await access.switchTo(ProcessAccess.Episode(runtime: episode))
        let running = Task { await episode.run() }
        await recorder.waitFor { $0 == .observing(.blocked(.outOfScope)) }

        // Act
        await episode.apply(OwnershipPlan(scope: .only([account.key]), posting: .silent))
        let history = await recorder.waitFor { state in
            switch state {
            case .observing(.blocked(.outOfScope)): false
            case .observing, .acquiring, .owning, .yielding: true
            }
        }
        let vended = await access.requestSender(for: account.key)
        let owned = await episode.coordinator.runtime(of: account.key)
        let stopping = Task { await episode.quit(.terminating) }
        appLock.release()
        await stopping.value
        await running.value

        // Assert
        #expect(history == [.observing(.blocked(.outOfScope)), .observing(.lowerPriority)])
        #expect(!history.contains { $0.isOwning || $0 == .acquiring })
        #expect(owned == nil)
        guard case .sender(let sender) = vended, let silent = sender as? SilentHomeserver else {
            Issue.record("no homeserver sender was vended")
            return
        }
        #expect(silent === unit.server)
        #expect(silent !== spareServer)
    }

    /// The rest of what agent access 2.6 lists beside the sender: ownership reads `notOwned` while idle, `owned` once the
    /// episode owns the account and `notOwned` again after it ended; the facts carry the stored server facts and the
    /// capabilities of the account's registry row (a guest's are a guest's), idle or not; and the change source's feed,
    /// started while idle, carries the owner's own record of a commit made once the episode owns the account. The source
    /// and the episode run as tracked tasks of the unit's clocks and the test settles after each step, so the relay has
    /// followed the switch and the acquisition before the commit, whatever order the scheduler runs the tasks in.
    @Test func processAccessReadsOwnershipFactsAndChangesAcrossEpisodes() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .app, time: time.timeSource)
        let member = try await unit.signIn()
        let guest = try await unit.signIn(access: .guest)
        for account in [member, guest] {
            try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        }
        let spare = try unit.processRuntime()
        let episode = try unit.processRuntime()
        let access = ProcessAccess(initial: spare)
        let idleOwnership = await access.ownership(of: member.key)
        let idleFacts = await access.facts(of: member.key)
        let guestFacts = await access.facts(of: guest.key)
        let unregistered = await access.facts(of: try AccountKey("cccccccccccccccccccccccccccccccc"))
        let changes = await access.changes(of: member.key)
        let subscription = changes.feed.subscribeToEveryCommit()
        let following = time.activity.root("test.changes") { await changes.run() }
        await time.settle()
        let recorder = OwnershipRecorder(episode.coordinator, account: member.key)
        await episode.apply(OwnershipPlan(scope: .only([member.key]), posting: .standard))
        await access.switchTo(ProcessAccess.Episode(runtime: episode))
        let running = time.activity.root("test.episode") { await episode.run() }
        await recorder.waitForOwning()
        await time.settle()
        _ = subscription.drain()

        // Act
        let owned = await access.ownership(of: member.key)
        let writer = try #require(await episode.coordinator.runtime(of: member.key)?.writer)
        let committed = try await writer.write(.commandImport(TraceID.random()), context: RuntimeUnit.context) { txn throws(StoreFailure) in
            try txn.execute(ProbeCommit.touch, NoBindings(), effect: .changes([.serverFacts: [.account]]))
        }
        await time.settle()
        let carried = subscription.drain()
        following.cancel()
        await following.value
        await episode.quit(.terminating)
        await running.value
        await access.episodeEnded()
        let ended = await access.ownership(of: member.key)

        // Assert
        #expect(idleOwnership == .notOwned)
        #expect(owned == .owned)
        #expect(ended == .notOwned)
        guard case .facts(let memberFacts) = idleFacts, case .facts(let guestOnes) = guestFacts else {
            Issue.record("the facts of a registered account were unavailable")
            return
        }
        #expect(memberFacts.server == .neverRecorded)
        #expect(memberFacts.capabilities.tokenAccess == AccountAccess.member.tokenAccess)
        #expect(guestOnes.capabilities.tokenAccess == AccountAccess.guest.tokenAccess)
        #expect(unregistered == .unavailable)
        #expect(carried.first == committed.record)
    }

    /// A change source carries every commit made after `changes(of:)` returned, however late its `run()` first runs: with
    /// the episode owning the account, the source is handed out, the owner commits, and only then does `run()` start. The
    /// source's starting position is the version read when it was handed out, so its relay finds the store past it and
    /// publishes a record at the commit's version; a position read when `run()` starts would already include the
    /// commit, and the feed would carry nothing.
    @Test func changeSourceRunAfterTheOwnersCommitStillCarriesIt() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .app, time: time.timeSource)
        let member = try await unit.signIn()
        try await unit.writeAsOwner(of: member.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let spare = try unit.processRuntime()
        let episode = try unit.processRuntime()
        let access = ProcessAccess(initial: spare)
        let recorder = OwnershipRecorder(episode.coordinator, account: member.key)
        await episode.apply(OwnershipPlan(scope: .only([member.key]), posting: .standard))
        await access.switchTo(ProcessAccess.Episode(runtime: episode))
        let running = time.activity.root("test.episode") { await episode.run() }
        await recorder.waitForOwning()
        await time.settle()
        let changes = await access.changes(of: member.key)
        let subscription = changes.feed.subscribeToEveryCommit()
        let writer = try #require(await episode.coordinator.runtime(of: member.key)?.writer)
        let committed = try await writer.write(.commandImport(TraceID.random()), context: RuntimeUnit.context) { txn throws(StoreFailure) in
            try txn.execute(ProbeCommit.touch, NoBindings(), effect: .changes([.serverFacts: [.account]]))
        }
        await time.settle()

        // Act
        let following = time.activity.root("test.changes") { await changes.run() }
        await time.settle()
        let carried = subscription.drain()
        following.cancel()
        await following.value
        await episode.quit(.terminating)
        await running.value

        // Assert
        #expect(carried.map { $0.version >= committed.record.version } == [true])
    }

    /// A change source of an account the process forgot (signed out or removed, `ProcessAccess.forget(_:)`) ends by
    /// itself: nothing of the account changes in this process again, so its relay and the agent's tasks over it end
    /// instead of waiting for the process to exit.
    @Test func aChangeSourceEndsOnceTheProcessForgetsItsAccount() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let member = try await unit.signIn()
        let spare = try unit.processRuntime()
        let access = ProcessAccess(initial: spare)
        let changes = await access.changes(of: member.key)
        let ended = Mutex(false)
        let following = time.activity.root("test.changes") {
            await changes.run()
            ended.withLock { $0 = true }
        }
        await time.settle()
        let before = ended.withLock { $0 }

        // Act
        await access.forget(member.key)
        await time.settle()
        let after = ended.withLock { $0 }
        following.cancel()
        await following.value

        // Assert
        #expect(!before)
        #expect(after)
    }

    /// While no episode runs, a sender wait parks on `ProcessAccess`'s switch signal with no time wait and gives no
    /// answer (the never-run runtime's sender is never vended); switching an episode in hands the waiter that episode's
    /// sender, not the stand-in's; after the episode ends a new wait parks again with no answer, and cancelling it
    /// answers `cancelled`. Each park is shown by the tracked activity reaching quiescence with the waiter parked.
    @Test func idleSenderWaitParksUntilAnEpisodeAndAgainAfterIt() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make(role: .agent)
        let spareServer = unit.spareServer()
        let spare = try unit.spareRuntime(spareServer: spareServer)
        let episode = try unit.processRuntime()
        let access = ProcessAccess(initial: spare)
        let account = try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        let activity = Activity.tracked()
        let waiting = activity.root("test.senderWait") { await access.requestSender(for: account) }
        await activity.quiescent()
        let parkedWhileIdle = activity.snapshot

        // Act
        await access.switchTo(ProcessAccess.Episode(runtime: episode))
        let vended = await waiting.value
        await access.episodeEnded()
        let afterEnd = activity.root("test.senderWaitAfterEnd") { await access.requestSender(for: account) }
        await activity.quiescent()
        let parkedAfterEnd = activity.snapshot
        afterEnd.cancel()
        let cancelled = await afterEnd.value

        // Assert
        #expect(parkedWhileIdle?.live == 1)
        #expect(parkedWhileIdle?.parked == ["test.senderWait"])
        #expect(parkedWhileIdle?.external == [])
        guard case .sender(let sender) = vended, let silent = sender as? SilentHomeserver else {
            Issue.record("no homeserver sender was vended")
            return
        }
        #expect(silent === unit.server)
        #expect(silent !== spareServer)
        #expect(parkedAfterEnd?.live == 1)
        #expect(parkedAfterEnd?.parked == ["test.senderWaitAfterEnd"])
        guard case .cancelled = cancelled else {
            Issue.record("a cancelled wait did not answer cancelled")
            return
        }
        #expect(await !access.episodeRunning)
    }
}

/// A commit that writes nothing of note, marking the server facts so a feed carries a recognisable record.
private enum ProbeCommit: StoreStatement {
    /// Touches the store's meta row.
    case touch

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "UPDATE store_meta SET id = id WHERE id = 1" }
    /// The core module.
    var module: SchemaModuleID { .core }
}
