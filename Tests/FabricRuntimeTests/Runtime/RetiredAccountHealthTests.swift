import FabricAccount
import FabricCore
import FabricRuntime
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

    /// The first health the board publishes for `account`.
    private static func firstHealth(of account: AccountKey, in changes: AsyncStream<HealthSnapshot>) async -> DeliveryHealth? {
        for await snapshot in changes where snapshot.account == account {
            return snapshot.health
        }
        return nil
    }
}
