import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The hand-over between the app's and the agent's production process runtimes on one data root and one manual time
/// source (backbone 3.2, 3.3; PN 1.3.3): the app's yield request makes the owning agent release, with its byte-less long
/// poll cancelled, and the app owns with the next generation; once the app's process ends, the agent standing by owns
/// with the generation after that. Every lease wait on the way is a tracked wait or a declared external one (CR-W13-57),
/// so the test follows each step by the ownership changes alone, with no clock read. The server's record of every
/// `/sync` start and end, by process, shows which process synced at each step: only the owner, one request at a time.
@Suite(.scratchDirectory)
struct RuntimeHandoverTests {
    /// The agent owns a signed-in account whose store finished its first sync (the agent owns only an initialised store);
    /// the app launches (its role lock taken first, as the host takes it), asks the agent to yield and owns at the
    /// agent's generation plus one while the agent observes at lower priority; the app quits and its role lock is
    /// released, and the agent owns again at the app's generation plus one.
    @Test func appOwnsAtTheAgentsNextGenerationAndTheStandingByAgentOwnsAtTheOneAfterOnceTheAppEnds() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let agent = try unit.processRuntime()
        let app = try ProcessRuntime(environment: unit.otherProcess(role: .app), agentStatus: .none, logouts: unit.logouts)
        let agentStates = OwnershipRecorder(agent.coordinator, account: account.key)
        let appStates = OwnershipRecorder(app.coordinator, account: account.key)
        let agentRunning = time.activity.root("test.agent") { await agent.run() }
        await agentStates.waitForOwning()
        await time.settle()
        let cancelledWhileTheAgentOwned = unit.server.cancelledByYield
        let appLock = try #require(await RoleLock.acquireApp(unit.paths, retryFor: .zero, time: time.timeSource).heldLock)

        // Act
        let appRunning = time.activity.root("test.app") { await app.run() }
        await appStates.waitForOwning()
        await agentStates.waitFor { $0 == .observing(.lowerPriority) }
        let cancelledByTheYield = unit.server.cancelledByYield
        await app.quit(.terminating)
        await appRunning.value
        appLock.release()
        let agentHistory = await agentStates.waitForOwning(times: 2)
        await agent.quit(.terminating)
        await agentRunning.value

        // Assert
        let agentGenerations = agentHistory.compactMap(\.ownedGeneration)
        let appGenerations = appStates.history.compactMap(\.ownedGeneration)
        #expect(appGenerations.count == 1)
        #expect(agentGenerations.count == 2)
        #expect(appGenerations.first?.value == agentGenerations.first.map { $0.value + 1 })
        #expect(agentGenerations.last?.value == appGenerations.first.map { $0.value + 1 })
        #expect(agentHistory.contains(.yielding(.requested)))
        #expect(cancelledWhileTheAgentOwned == 0)
        #expect(cancelledByTheYield > 0)
    }

    /// The agent owns a signed-in account and its `/sync` is open; it hears none of the app's signals (its process frozen,
    /// as `SIGSTOP` leaves it, handles no `yieldRequested`), and no app role lock is taken, so nothing makes it yield. The
    /// app launches, asks for the account and waits past the awake time after which it escalates, and its probe cannot
    /// confirm the holder: over that window the app sends no `/sync` and never owns. Once the agent's process ends, the app
    /// owns and its `/sync` requests reach the server as the app's (C55, backbone 2.6, ES 2.1).
    @Test func appWaitingForAFrozenAgentSendsNoSyncAndSyncsOnceItOwns() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let agent = try unit.processRuntime()
        let app = try ProcessRuntime(environment: unit.otherProcess(role: .app, signals: .cutOff), agentStatus: .none, logouts: unit.logouts)
        let agentStates = OwnershipRecorder(agent.coordinator, account: account.key)
        let appStates = OwnershipRecorder(app.coordinator, account: account.key)
        let agentRunning = time.activity.root("test.agent") { await agent.run() }
        await agentStates.waitForOwning()
        await unit.server.waitForSyncs(from: .agent, count: 1)

        // Act
        let appRunning = time.activity.root("test.app") { await app.run() }
        await appStates.waitFor { $0 == .observing(.waitingForYield) || $0.isOwning }
        await time.settle()
        await time.advance(by: YieldEscalation.idleThreshold + .seconds(2))
        let window = unit.server.syncTraffic
        let appOwnedInTheWindow = appStates.history.contains(where: \.isOwning)
        await agent.quit(.terminating)
        await agentRunning.value
        await appStates.waitForOwning()
        await unit.server.waitForSyncs(from: .app, count: 1)
        let afterTheHandOver = Array(unit.server.syncTraffic.dropFirst(window.count))
        await app.quit(.terminating)
        await appRunning.value

        // Assert
        #expect(window.senders.contains(.agent))
        #expect(!window.senders.contains(.app))
        #expect(!appOwnedInTheWindow)
        #expect(afterTheHandOver.senders.contains(.app))
        #expect(!afterTheHandOver.senders.contains(.agent))
    }

    /// The agent owns and syncs; the app launches and asks it to yield, and the request reaches the agent only once the
    /// app has settled behind the agent's lease (`observing(.waitingForYield)`; a lease that let both take the lock would
    /// have it owning instead, its `/sync` open beside the agent's long poll). Then the app owns, quits, and the agent
    /// standing by owns again: the server's record of every `/sync` start and end never shows two open at once, the
    /// senders take turns agent, app, agent (the standing-by agent sends none while the app owns), and every request that
    /// started has ended once both processes quit (C12, backbone 2.6, 3.3). The test takes the app's role lock only once
    /// the agent settled, so no probe of the agent's (`RoleLock.isAppRunning`, a momentary shared lock) is under way.
    @Test func atMostOneSyncIsOpenAtEveryStepOfAHandOverAndBack() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let agent = try unit.processRuntime()
        let hold = SignalHold()
        let app = try ProcessRuntime(environment: unit.otherProcess(role: .app, signals: .held(hold)), agentStatus: .none, logouts: unit.logouts)
        let agentStates = OwnershipRecorder(agent.coordinator, account: account.key)
        let appStates = OwnershipRecorder(app.coordinator, account: account.key)
        let agentRunning = time.activity.root("test.agent") { await agent.run() }
        await agentStates.waitForOwning()
        await unit.server.waitForSyncs(from: .agent, count: 1)
        await time.settle()
        let appLock = try #require(await RoleLock.acquireApp(unit.paths, retryFor: .zero, time: time.timeSource).heldLock)

        // Act
        let appRunning = time.activity.root("test.app") { await app.run() }
        await appStates.waitFor { $0 == .observing(.waitingForYield) || $0.isOwning }
        await time.settle()
        hold.release()
        await appStates.waitForOwning()
        await unit.server.waitForSyncs(from: .app, count: 1)
        let toTheApp = unit.server.syncTraffic
        try #require(toTheApp.mostInFlight == 1)
        await app.quit(.terminating)
        await appRunning.value
        appLock.release()
        await agentStates.waitForOwning(times: 2)
        let agentSyncsBefore = toTheApp.senders.filter { $0 == .agent }.count
        await unit.server.waitForSyncs(from: .agent, count: agentSyncsBefore + 1)
        await agent.quit(.terminating)
        await agentRunning.value
        let traffic = unit.server.syncTraffic

        // Assert
        #expect(traffic.mostInFlight == 1)
        #expect(traffic.senders.turns == [.agent, .app, .agent])
        #expect(traffic.openAtTheEnd == 0)
    }
}

extension [RuntimeRole] {
    /// The roles with each run of the same role folded into one: who sent `/sync` requests, turn by turn.
    fileprivate var turns: [RuntimeRole] {
        reduce(into: []) { turns, role in
            if turns.last != role {
                turns.append(role)
            }
        }
    }
}

extension RoleLockAttempt {
    /// The held lock of an `acquired` attempt, nil when the lock was held elsewhere or could not be taken.
    fileprivate var heldLock: HeldRoleLock? {
        if case .acquired(let lock) = self {
            return lock
        }
        return nil
    }
}

extension OwnershipState {
    /// The generation of an `owning` state, nil for every other state.
    fileprivate var ownedGeneration: OwnershipGeneration? {
        if case .owning(let generation) = self {
            return generation
        }
        return nil
    }
}
