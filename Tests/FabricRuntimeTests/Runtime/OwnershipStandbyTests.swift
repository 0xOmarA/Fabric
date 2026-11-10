import FabricAccount
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The agent's standby while the app runs (backbone 3.3, PN 1.3.2, agent access 2.4): the account's state follows a
/// change of the registry or the plan at once, while the app keeps `app.lock`, and every wait of the process shares one
/// thread blocked on `app.lock`. The app's commits wake nothing. The oracles are the coordinator's state, the registry
/// row reads the coordinator made and the activity's external waits on `app.lock`; every clock is a manual source the
/// test alone moves, read once the tracked tasks settled.
@Suite(.scratchDirectory)
struct OwnershipStandbyTests {
    /// The app holds `app.lock`, so the agent's loop stands by. The app's commits (`changed`) read nothing again; a
    /// registry change that leaves the account ownable reads its row again and stands by on the same thread; the
    /// account then retired, the next registry change reports it not ownable at once, while the app still runs. A
    /// standby that only the app's quit ended would report `lowerPriority` until the app quits, one that each wait
    /// started anew would block a second thread, and one the commits woke would read the registry at every commit.
    @Test func aRegistryChangeWhileTheAppRunsIsReportedAtOnceOnTheOneStandbyThread() async throws {
        // Arrange
        let time = ManualTimeSource()
        let rowRead = AccountRowReadAction()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource, accountSet: .rowRead(rowRead))
        let account = try await unit.signIn()
        let appLock = try await Self.holdAppLock(unit, time: time)
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let running = time.activity.root("test.coordinator") { await coordinator.run(account) }
        await time.settle()
        let standing = (await coordinator.state(of: account.key), rowRead.rowReads)

        // Act
        for _ in 0..<3 {
            await coordinator.changed(account.key)
        }
        await time.settle()
        let readsAfterCommits = rowRead.rowReads
        await coordinator.changedAll()
        await time.settle()
        let afterUnchanged = (await coordinator.state(of: account.key), rowRead.rowReads, Self.standbyThreads(time))
        let row = try #require(try await unit.registry.accounts().first { $0.key == account.key })
        _ = try await unit.registry.transition(account.key, from: row.sequence, to: .retired(.sealingKeyLost))
        await coordinator.changedAll()
        await time.settle()
        let afterRetired = await coordinator.state(of: account.key)
        let appStillRunning = RoleLock.isAppRunning(unit.paths) == .running
        await coordinator.yieldAll(.terminating)
        appLock.release()
        await running.value

        // Assert
        #expect(standing.0 == .observing(.lowerPriority))
        #expect(standing.1 == 1)
        #expect(readsAfterCommits == 1)
        #expect(afterUnchanged.0 == .observing(.lowerPriority))
        #expect(afterUnchanged.1 == 2)
        #expect(afterUnchanged.2 == 1)
        #expect(afterRetired == .observing(.blocked(.stageNotOwnable)))
        #expect(appStillRunning)
    }

    /// The app holds `app.lock` and the agent's loop stands by; the agent's plan changes so it serves no account (agent
    /// access 2.4): the account's state says it is out of scope at once, while the app still runs, rather than
    /// `lowerPriority` until the app quits.
    @Test func aPlanChangeWhileTheAppRunsIsReportedAtOnce() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        let appLock = try await Self.holdAppLock(unit, time: time)
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let running = time.activity.root("test.coordinator") { await coordinator.run(account) }
        await time.settle()
        let standing = await coordinator.state(of: account.key)

        // Act
        await coordinator.apply(OwnershipPlan(scope: .only([]), posting: .standard))
        await time.settle()
        let afterPlan = await coordinator.state(of: account.key)
        let appStillRunning = RoleLock.isAppRunning(unit.paths) == .running
        await coordinator.yieldAll(.terminating)
        appLock.release()
        await running.value

        // Assert
        #expect(standing == .observing(.lowerPriority))
        #expect(afterPlan == .observing(.blocked(.outOfScope)))
        #expect(appStillRunning)
    }

    /// How many threads of the test's process are blocked on `app.lock` now.
    private static func standbyThreads(_ time: ManualTimeSource) -> Int {
        (time.activity.snapshot?.external ?? []).filter { $0 == RoleLock.appStandbyWaitSource }.count
    }

    /// Takes `app.lock` as a running app does, for the unit's data root.
    private static func holdAppLock(_ unit: RuntimeUnit, time: ManualTimeSource) async throws -> HeldRoleLock {
        guard case .acquired(let appLock) = await RoleLock.acquireApp(unit.paths, retryFor: .zero, time: time.timeSource) else {
            throw StandbyAppLockTaken()
        }
        return appLock
    }
}

/// `app.lock` was held already when a test took it.
private struct StandbyAppLockTaken: Error {}
