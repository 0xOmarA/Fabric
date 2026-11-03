import FabricAccount
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// PN-S42's integrity variant through the production process runtimes of both roles (PN 1.10, 1.10.3; EI 1.6, 1.7; C13,
/// C15): an account store restored from an older copy, whose Keychain item records a custody watermark ahead of it, is
/// retired by the first custody check, shown as `storeIntegrity` in the agent that checked it and in an app launched
/// afterwards, owned by neither, and costs one alerting health notice and no other notification. Every clock of both
/// processes is one manual source; each step waits on the event that ends it.
@Suite(.scratchDirectory)
struct RolledBackStoreRuntimeTests {
    /// The account's store is initialised, then its Keychain item is moved ahead of it (what a mirror write after the
    /// copy was taken leaves once the copy is restored). The agent's runtime checks custody, retires the account
    /// `rolledBack(keychainAhead)` and shows one alerting `storeIntegrity` notice recorded shown; an app launched
    /// afterwards reads the retirement from the registry and shows the same problem. Neither process ever owns the
    /// account, and once both quit the presenter holds that one notice and nothing else was ever added.
    @Test func rolledBackStoreIsRetiredInBothRolesAndItsNotificationsAreNeverAddedAgain() async throws {
        // Arrange
        let time = ManualTimeSource()
        let center = NoticeCenter()
        let unit = try await RuntimeUnit.make(role: .agent, presenting: .given(center), time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        unit.setMirroredWatermark(of: account.key, to: 1_000)
        let status = try await AgentStatusStore.open(unit.paths, profile: .host)
        let agent = try ProcessRuntime(environment: unit.environment, agentStatus: .writing(status), logouts: unit.logouts)
        let agentStates = OwnershipRecorder(agent.coordinator, account: account.key)
        let agentHealth = unit.environment.board.changes()
        let appEnvironment = unit.otherProcess(role: .app)
        let app = try ProcessRuntime(environment: appEnvironment, agentStatus: .none, logouts: unit.logouts)
        let appStates = OwnershipRecorder(app.coordinator, account: account.key)
        let appHealth = appEnvironment.board.changes()
        let identifier = try NotificationIdentifier.health(.account(account.key))

        // Act
        let agentRunning = time.activity.root("test.agent") { await agent.run() }
        let shownByTheAgent = await Self.firstProblem(of: account.key, in: agentHealth)
        await center.addsReached(1)
        let records = try await status.healthNoticeRecords()
        let appRunning = time.activity.root("test.app") { await app.run() }
        let shownByTheApp = await Self.firstProblem(of: account.key, in: appHealth)
        await app.quit(.terminating)
        await appRunning.value
        await agent.quit(.terminating)
        await agentRunning.value
        guard case .found(let row) = try await unit.registry.account(account.key) else {
            Issue.record("the retired account's row is gone")
            return
        }

        // Assert
        let integrity = DeliveryHealth.degraded(.storeIntegrity(.retired(.rolledBack(.keychainAhead))))
        #expect(shownByTheAgent == integrity)
        #expect(shownByTheApp == integrity)
        #expect(row.stage == .retired(.rolledBack(.keychainAhead)))
        #expect(agentStates.history.filter(\.isOwning).isEmpty)
        #expect(appStates.history.filter(\.isOwning).isEmpty)
        let adds = await center.adds
        #expect(adds.map(\.identifier) == [identifier])
        #expect(adds.map(\.sound) == [.standard])
        #expect(records.map(\.state) == [.shown])
    }

    /// The first degraded health the board publishes for `account`.
    private static func firstProblem(of account: AccountKey, in changes: TrackedStream<HealthSnapshot>) async -> DeliveryHealth? {
        for await snapshot in changes where snapshot.account == account {
            if case .degraded = snapshot.health {
                return snapshot.health
            }
        }
        return nil
    }
}
