import FabricAPI
import FabricAccount
import FabricCore
import FabricNotify
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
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
        let unit = try await RuntimeUnit.make(role: .agent, suspending: ManualClock(), continuous: ManualClock())
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        guard case .acquired(let appLock) = await RoleLock.acquireApp(unit.paths, retryFor: .zero, time: unit.environment.time) else {
            Issue.record("the test could not take app.lock as the app")
            return
        }
        let spare = try unit.processRuntime()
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
        guard case .sender(let sender) = vended, let silent = sender as? SilentHomeserver, let expected = episode.environment.network.sender as? SilentHomeserver else {
            Issue.record("the episode's sender was not vended")
            return
        }
        #expect(silent === expected)
    }

    /// The rest of what agent access 2.6 lists beside the sender: ownership reads `notOwned` while idle, `owned` once the
    /// episode owns the account and `notOwned` again after it ended; the facts carry the stored server facts and the
    /// capabilities of the account's registry row (a guest's are a guest's), idle or not; and the change source's feed,
    /// started while idle, carries the owner's commit once the episode owns the account.
    @Test func processAccessReadsOwnershipFactsAndChangesAcrossEpisodes() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make(role: .app, suspending: ManualClock(), continuous: ManualClock())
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
        let following = Task { await changes.run() }
        let recorder = OwnershipRecorder(episode.coordinator, account: member.key)
        await episode.apply(OwnershipPlan(scope: .only([member.key]), posting: .standard))
        await access.switchTo(ProcessAccess.Episode(runtime: episode))
        let running = Task { await episode.run() }
        await recorder.waitForOwning()

        // Act
        let owned = await access.ownership(of: member.key)
        let writer = try #require(await episode.coordinator.runtime(of: member.key)?.writer)
        _ = try await writer.write(.commandImport(TraceID.random()), context: RuntimeUnit.context) { txn throws(StoreFailure) in
            try txn.execute(ProbeCommit.touch, NoBindings(), effect: .changes([.serverFacts: [.account]]))
        }
        var wakeups = subscription.wakeups.makeAsyncIterator()
        var carried: [CommitRecord] = []
        while !carried.contains(where: { $0.changes.kinds.contains(.serverFacts) }), await wakeups.next() != nil {
            carried += subscription.drain()
        }
        await episode.quit(.terminating)
        await running.value
        await access.episodeEnded()
        let ended = await access.ownership(of: member.key)
        following.cancel()
        await following.value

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
        #expect(carried.contains { $0.changes.kinds.contains(.serverFacts) })
    }

    /// With no episode a sender wait parks; switching an episode in hands it that episode's sender; after the episode
    /// ends a new wait parks again, and cancelling it answers `cancelled`.
    @Test func senderWaitsForAnEpisodeAndEndsWithIt() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make(role: .agent)
        let spare = try unit.processRuntime()
        let episode = try unit.processRuntime()
        let access = ProcessAccess(initial: spare)
        let account = try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        let idleBefore = await access.episodeRunning
        let waiting = Task { await access.requestSender(for: account) }

        // Act
        await access.switchTo(ProcessAccess.Episode(runtime: episode))
        let vended = await waiting.value
        await access.episodeEnded()
        let afterEnd = Task { await access.requestSender(for: account) }
        afterEnd.cancel()
        let cancelled = await afterEnd.value

        // Assert
        #expect(!idleBefore)
        guard case .sender(let sender) = vended, let silent = sender as? SilentHomeserver, let expected = episode.environment.network.sender as? SilentHomeserver else {
            Issue.record("the episode's sender was not vended")
            return
        }
        #expect(silent === expected)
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
