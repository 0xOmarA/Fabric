import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// C66 through the production process runtimes of both roles on one data root and one manual time source (EI 1.11,
/// PN 1.3.2, backbone 3.3): the app owns the account and the agent stands by behind `app.lock`; the user's logout enters
/// the journal (`loggingOut(.stoppingOwners)`) and the app quits before it hears the registry change, so the agent's
/// journal runs the wipe. The agent's ownership loop makes its next attempt when the app's role lock goes, and its
/// journal takes the wipe's lease when the app's owner lease goes; each test fixes one order of the two. In both the
/// agent never owns the logging-out account and the account directory is gone once the journal waits on the server
/// logout (the silent server holds `POST /logout`), and stays gone after the agent's attempt.
@Suite(.scratchDirectory)
struct StandbyLogoutWipeTests {
    /// The ownership loop's attempt comes first: the journal waits on the pending-logout item's Keychain write while the
    /// app quits and its role lock goes, the agent's attempt finds the stage logging out and observes, and only then
    /// does the journal go on, take the free lease and wipe.
    @Test func standbyAgentsAttemptBeforeItsJournalsWipeLeaseNeverOwnsAndTheDirectoryIsGone() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let standby = try await StandbyPair.start(unit, account: account.key, time: time)
        unit.keychain.holdWrites(to: unit.namespace.pendingLogoutItem(account.key))

        // Act
        try await unit.beginLogout(account.key)
        await unit.keychain.waitForHeldWrite()
        await standby.quitApp()
        let attempt = await standby.agentsAttempt()
        await time.settle()
        let presentAtTheAttempt = unit.storeExists(account.key)
        unit.keychain.openWrites(to: unit.namespace.pendingLogoutItem(account.key))
        try await unit.waitForStage(account.key, .loggingOut(.serverLogout))
        await time.settle()
        let presentAfterTheWipe = unit.storeExists(account.key)
        let agentOwned = standby.agentStates.history.contains(where: \.isOwning)
        await standby.quitAgent()

        // Assert
        #expect(attempt == .observing(.blocked(.stageNotOwnable)))
        #expect(presentAtTheAttempt)
        #expect(!presentAfterTheWipe)
        #expect(!agentOwned)
    }

    /// The journal's wipe lease comes first: it waits on the lock the app's owner holds, takes it once the app quits and
    /// wipes while the app's role lock is still held, and the agent's attempt after the role lock goes finds the stage
    /// logging out and observes.
    @Test func standbyAgentsJournalWipesBeforeItsAttemptNeverOwnsAndTheDirectoryStaysGone() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let standby = try await StandbyPair.start(unit, account: account.key, time: time)

        // Act
        try await unit.beginLogout(account.key)
        await time.settle()
        await standby.quitAppKeepingItsRoleLock()
        try await unit.waitForStage(account.key, .loggingOut(.serverLogout))
        await time.settle()
        let presentAfterTheWipe = unit.storeExists(account.key)
        standby.releaseAppRoleLock()
        let attempt = await standby.agentsAttempt()
        await time.settle()
        let presentAfterTheAttempt = unit.storeExists(account.key)
        let agentOwned = standby.agentStates.history.contains(where: \.isOwning)
        await standby.quitAgent()

        // Assert
        #expect(attempt == .observing(.blocked(.stageNotOwnable)))
        #expect(!presentAfterTheWipe)
        #expect(!presentAfterTheAttempt)
        #expect(!agentOwned)
    }
}

/// The two processes of a C66 test: the app owning the account behind its role lock, which the test holds as the app's
/// host does, and the agent standing by. The app hears none of the unit's signals (`UnitSignalLink.cutOff`), so it never
/// learns of the logout and keeps its lease until it quits.
private final class StandbyPair: Sendable {
    /// The app's role lock.
    private let appLock: HeldRoleLock
    /// The app's process runtime.
    private let app: ProcessRuntime
    /// The app's run.
    private let appRunning: Task<Void, Never>
    /// The agent's process runtime.
    private let agent: ProcessRuntime
    /// The agent's run.
    private let agentRunning: Task<Void, Never>
    /// The agent's ownership states of the account.
    let agentStates: OwnershipRecorder

    /// The pair of its parts.
    private init(
        appLock: HeldRoleLock, app: ProcessRuntime, appRunning: Task<Void, Never>, agent: ProcessRuntime, agentRunning: Task<Void, Never>,
        agentStates: OwnershipRecorder
    ) {
        self.appLock = appLock
        self.app = app
        self.appRunning = appRunning
        self.agent = agent
        self.agentRunning = agentRunning
        self.agentStates = agentStates
    }

    /// Takes the app's role lock, runs the app until it owns `account`, then runs the agent, which stands by behind the
    /// role lock, and settles.
    static func start(_ unit: RuntimeUnit, account: AccountKey, time: ManualTimeSource) async throws -> StandbyPair {
        guard case .acquired(let appLock) = await RoleLock.acquireApp(unit.paths, retryFor: .zero, time: time.timeSource) else {
            throw StandbyPairError.appLockHeld
        }
        let app = try ProcessRuntime(environment: unit.otherProcess(role: .app, signals: .cutOff), agentStatus: .none, logouts: unit.logouts)
        let appStates = OwnershipRecorder(app.coordinator, account: account)
        let appRunning = time.activity.root("test.app") { await app.run() }
        await appStates.waitForOwning()
        let agent = try unit.processRuntime()
        let agentStates = OwnershipRecorder(agent.coordinator, account: account)
        let agentRunning = time.activity.root("test.agent") { await agent.run() }
        await time.settle()
        return StandbyPair(
            appLock: appLock, app: app, appRunning: appRunning, agent: agent, agentRunning: agentRunning, agentStates: agentStates)
    }

    /// The app quits and its host then releases the role lock, as the app's process ends.
    func quitApp() async {
        await quitAppKeepingItsRoleLock()
        releaseAppRoleLock()
    }

    /// The app's runtime quits, releasing its owner lease; its role lock stays held.
    func quitAppKeepingItsRoleLock() async {
        await app.quit(.terminating)
        await appRunning.value
    }

    /// The app's host releases the role lock.
    func releaseAppRoleLock() {
        appLock.release()
    }

    /// The state the agent's ownership loop reached first once its attempt ran: a block (the stage must be the logging
    /// out one) or ownership, which a correct loop never reaches for a logging-out account.
    func agentsAttempt() async -> OwnershipState? {
        let history = await agentStates.waitFor { state in
            if case .observing(.blocked) = state {
                return true
            }
            return state.isOwning
        }
        return history.first { state in
            if case .observing(.blocked) = state {
                return true
            }
            return state.isOwning
        }
    }

    /// The agent quits.
    func quitAgent() async {
        await agent.quit(.terminating)
        await agentRunning.value
    }
}

/// Why a C66 pair could not start.
private enum StandbyPairError: Error {
    /// `app.lock` was held already.
    case appLockHeld
}
