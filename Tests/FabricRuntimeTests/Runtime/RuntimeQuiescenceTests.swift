import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The production process runtime on a manual time source (backbone 3.7, docs/TESTING.md 2): every loop it runs, the
/// ownership coordinator's, the owner's and the helpers', parks at a tracked wait, so `settle` returns once the process
/// owns its account and nothing is left running; a quit ends every tracked task and cancels every timer; and the
/// agent's `ownershipUnavailable` timer (PN 1.10.2) fires at exactly two minutes of awake time without owning.
@Suite(.scratchDirectory)
struct RuntimeQuiescenceTests {
    /// The app's runtime acquires a signed-in account over a homeserver that never answers: once it owns the account
    /// and the source settled, no tracked task is running, none was miscounted, the process's helpers, the account's
    /// ownership loop and its sync loop are parked tracked tasks, and the long poll waits outside as an external wait.
    @Test func processRuntimeIsQuiescentOnceItOwnsAnAccount() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .app, time: time.timeSource)
        let account = try await unit.signIn()
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.process") { await runtime.run() }
        await recorder.waitForOwning()

        // Act
        await time.settle()
        let snapshot = time.activity.snapshot
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(snapshot?.running == [])
        #expect(snapshot?.busy == 0)
        #expect(snapshot?.imbalances == 0)
        let parked = Set(snapshot?.parked ?? [])
        #expect(parked.isSuperset(of: Self.labelsWhileOwning))
        #expect(snapshot?.external.contains("silentHomeserver.request") == true)
    }

    /// Tracked tasks an owning app process parks, one or more per loop this package moved onto tracked groups: the
    /// process's helpers, the account's ownership loop, the owner's loops and their supervision, and the ledger's and
    /// restriction release's waits.
    static let labelsWhileOwning: Set<String> = [
        "process.authorization", "process.logoutJournal", "process.lateKeychainAnswers", "process.signals", "process.safetyPasses",
        "process.storedLocks", "process.guestUpgradeRecovery", "ownership.account", "owner.teardownRequest", "owner.sync",
        "owner.reconciler", "owner.work", "owner.loop", "owner.helper", "loop.sync", "loop.sync.restarts", "loop.serverFacts",
        "ledgerDeadlines.commits", "ledgerDeadlines.loop", "loop.restrictionRelease.deadline", "loop.restrictionRelease.signal",
    ]

    /// After the owning process quits, every tracked task it started has ended and no timer is left on either clock.
    @Test func quitEndsEveryTrackedTaskAndTimerOfTheProcess() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .app, time: time.timeSource)
        let account = try await unit.signIn()
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.process") { await runtime.run() }
        await recorder.waitForOwning()
        await time.settle()
        let sleepersWhileOwning = time.sleeperCount

        // Act
        await runtime.quit(.terminating)
        await running.value
        await time.settle()

        // Assert
        #expect(sleepersWhileOwning > 0)
        #expect(time.activity.snapshot?.live == 0)
        #expect(time.sleeperCount == 0)
    }

    /// The agent cannot own an account whose sealing key is gone: the account waits blocked on custody, and its
    /// ownership source shows nothing for 2 minutes less a second of awake time and `ownershipUnavailable` at exactly 2
    /// minutes, with no other change to wake the wait.
    @Test func agentReportsOwnershipUnavailableAtTwoMinutesOfAwakeTimeWithoutOwning() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        _ = unit.keychain.delete(unit.namespace.sealingKeyItem(account.key))
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.process") { await runtime.run() }
        await recorder.waitFor { $0 == .observing(.blocked(.custody)) }
        await time.settle()

        // Act
        await time.advance(by: OwnershipCoordinator.ownershipUnavailableAfter - .seconds(1))
        let beforeTheBound = await unit.environment.board.report(of: .ownership, account: account.key)
        await time.advance(by: .seconds(1))
        let atTheBound = await unit.environment.board.report(of: .ownership, account: account.key)
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(beforeTheBound == .clear)
        #expect(atTheBound == .problem(.ownershipUnavailable))
    }
}
