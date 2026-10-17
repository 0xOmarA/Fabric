import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import Testing

/// A retired account's health in a process that never checked its custody (PN 1.10; C13: the integrity problem is
/// raised in both processes; PN-S42's integrity variant).
@Suite(.scratchDirectory)
struct RetiredAccountHealthTests {
    /// The agent's custody check retired a rolled-back store and the agent showed `storeIntegrity`. An app launched
    /// afterwards runs no ownership loop for the retired account, so no custody check: it still shows the retirement,
    /// read from the registry stage.
    @Test(.timeLimit(.minutes(1)))
    func processStartedAfterARetirementShowsStoreIntegrity() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make()
        let account = try await unit.signIn()
        _ = try await AccountRetirement(registry: unit.registry).retire(account.key, reason: .rolledBack(.keychainAhead))
        let runtime = try unit.processRuntime()
        let changes = unit.environment.board.changes()

        // Act
        let running = Task { await runtime.run() }
        let shown = await Self.firstHealth(of: account.key, in: changes)
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(shown == .degraded(.storeIntegrity(.retired(.rolledBack(.keychainAhead)))))
    }

    /// A registry read that fails while a retirement is shown changes nothing: the retirement stays shown and no
    /// clear is asked for, so a transient registry error is never taken as "no retirement" (C15). The next read that
    /// succeeds and finds the account no longer retired (its logout began) clears it.
    @Test(.timeLimit(.minutes(1)))
    func failedRegistryReadKeepsTheShownRetirement() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make()
        let account = try await unit.signIn()
        _ = try await AccountRetirement(registry: unit.registry).retire(account.key, reason: .rolledBack(.keychainAhead))
        let retiredRows = try await unit.registry.accounts()
        try await unit.beginLogout(account.key)
        let leftRows = try await unit.registry.accounts()
        var display = RetirementDisplay()

        // Act
        let first = display.reports(after: .read(retiredRows))
        let failed = display.reports(after: .unreadable(.store(.busy)))
        let showingAfterFailure = display.showing
        let left = display.reports(after: .read(leftRows))

        // Assert
        #expect(first == [RetirementReport(account: account.key, report: .problem(.storeIntegrity(.retired(.rolledBack(.keychainAhead)))))])
        #expect(failed.isEmpty)
        #expect(showingAfterFailure == [account.key])
        #expect(left == [RetirementReport(account: account.key, report: .clear)])
        #expect(display.showing.isEmpty)
    }

    /// The first health the board publishes for `account`.
    private static func firstHealth(of account: AccountKey, in changes: AsyncStream<HealthSnapshot>) async -> DeliveryHealth? {
        for await snapshot in changes where snapshot.account == account {
            return snapshot.health
        }
        return nil
    }
}
