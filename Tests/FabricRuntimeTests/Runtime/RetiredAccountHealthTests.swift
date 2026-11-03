import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// A retired account's health in a process that never checked its custody (PN 1.10; C13: the integrity problem is
/// raised in both processes; PN-S42's integrity variant).
@Suite(.scratchDirectory)
struct RetiredAccountHealthTests {
    /// The agent's custody check retired a rolled-back store and the agent showed `storeIntegrity`. An app launched
    /// afterwards runs no ownership loop for the retired account, so no custody check: it still shows the retirement,
    /// read from the registry stage.
    @Test
    func aProcessLaunchedAfterARetirementShowsStoreIntegrityFromTheRegistry() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let account = try await unit.signIn()
        _ = try await AccountRetirement(registry: unit.registry).retire(account.key, reason: .rolledBack(.keychainAhead))
        let runtime = try unit.processRuntime()
        let changes = unit.environment.board.changes()

        // Act
        let running = time.activity.root("test.runtime") { await runtime.run() }
        let shown = await Self.firstHealth(of: account.key, in: changes)
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(shown == .degraded(.storeIntegrity(.retired(.rolledBack(.keychainAhead)))))
    }

    /// The running process shows a retirement, and then two reads of the account set fail (the first safety pass
    /// reads it and fails; the second one's read starting proves the first failed read was handled): the board still
    /// shows `storeIntegrity`, so a failed read is never taken as an empty registry (C15).
    @Test
    func failedRegistryReadsInLaterSafetyPassesKeepTheRetirementShown() async throws {
        // Arrange
        let time = ManualTimeSource()
        let faults = AccountSetFaults()
        let unit = try await RuntimeUnit.make(time: time.timeSource, accountSet: .faulted(faults))
        let account = try await unit.signIn()
        _ = try await AccountRetirement(registry: unit.registry).retire(account.key, reason: .rolledBack(.keychainAhead))
        let runtime = try unit.processRuntime()
        let changes = unit.environment.board.changes()
        let running = time.activity.root("test.runtime") { await runtime.run() }
        let shownBefore = await Self.firstHealth(of: account.key, in: changes)

        // Act
        faults.fail(with: .store(.io(code: 10)))
        await time.advance(by: ProcessRuntime.safetyInterval)
        await faults.waitForReads(2)
        await time.advance(by: ProcessRuntime.safetyInterval)
        await faults.waitForReads(3)
        let shownAfter = await unit.environment.board.health(of: account.key)
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(shownBefore == .degraded(.storeIntegrity(.retired(.rolledBack(.keychainAhead)))))
        #expect(shownAfter == .degraded(.storeIntegrity(.retired(.rolledBack(.keychainAhead)))))
    }

    /// The process's first read of the account set fails with `busy`: the runtime reads it again after the backoff
    /// (at most 2 s for the first retry, backbone 4.6), with no `accountsChanged` and no safety pass, and then shows
    /// the retirement it could not read at launch (backbone 5.2: a registry `busy` is retried after a backoff; C15).
    @Test
    func aRegistryBusyAtLaunchIsReadAgainAfterTwoSecondsAndShowsTheRetirement() async throws {
        // Arrange
        let time = ManualTimeSource()
        let faults = AccountSetFaults()
        faults.fail(with: .store(.busy))
        let unit = try await RuntimeUnit.make(time: time.timeSource, accountSet: .faulted(faults))
        let account = try await unit.signIn()
        _ = try await AccountRetirement(registry: unit.registry).retire(account.key, reason: .rolledBack(.keychainAhead))
        let runtime = try unit.processRuntime()
        let changes = unit.environment.board.changes()
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await faults.waitForReads(1)
        await time.settle()
        let shownWhileUnreadable = await unit.environment.board.report(of: .custody, account: account.key)
        faults.pass()

        // Act
        await time.advance(by: .seconds(2))
        let shown = await Self.firstHealth(of: account.key, in: changes)
        let reads = faults.reads
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(shownWhileUnreadable == .clear)
        #expect(shown == .degraded(.storeIntegrity(.retired(.rolledBack(.keychainAhead)))))
        #expect(reads == 2)
    }

    /// The display alone: a registry read that fails while a retirement is shown changes nothing, the retirement
    /// stays shown and no clear is asked for (C15). The next read that succeeds and finds the account no longer
    /// retired (its logout began) clears it.
    @Test
    func retirementDisplayKeepsAShownRetirementAcrossAnUnreadableRegistry() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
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
    private static func firstHealth(of account: AccountKey, in changes: TrackedStream<HealthSnapshot>) async -> DeliveryHealth? {
        for await snapshot in changes where snapshot.account == account {
            return snapshot.health
        }
        return nil
    }
}
