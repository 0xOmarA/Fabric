import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// A quit always ends the coordinator's loops (backbone 3.3, PN 1.3.2): a wait for a lock another process keeps
/// returns at once, in the app's wait for a yield, in the agent's blocking acquisition and in the agent's wait for the
/// app to quit (also when the quit came while the attempt read the registry), and a quit that comes before an
/// account's loop first reaches the coordinator keeps that loop from ever acquiring. Every clock is a manual
/// source the test alone moves; a loop started after the quit is read once its tracked tasks settled.
@Suite(.scratchDirectory)
struct OwnershipQuitTests {
    /// Another process holds the lock and never yields (a stopped agent); the app waits for the yield. The app quits:
    /// the account's loop returns while the other process still holds the lock, and nothing was owned.
    @Test
    func aQuitEndsTheAppsWaitForAYieldWhileTheHolderKeepsTheLock() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let account = try await unit.signIn()
        let holder = try await unit.holdLockElsewhere(account.key)
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let recorder = OwnershipRecorder(coordinator, account: account.key)
        let running = time.activity.root("test.coordinator") { await coordinator.run(account) }
        await recorder.waitFor { $0 == .observing(.waitingForYield) }

        // Act
        await coordinator.yieldAll(.terminating)
        await running.value
        let heldAfterQuit = try await !unit.lockIsFree(account.key)
        let stateAfterQuit = await coordinator.state(of: account.key)
        holder.release()

        // Assert
        #expect(heldAfterQuit)
        #expect(recorder.history.filter(\.isOwning).isEmpty)
        #expect(stateAfterQuit == .observing(.lowerPriority))
    }

    /// Another process holds the lock; the agent blocks for it. The agent stops: the account's loop returns while the
    /// other process still holds the lock, and nothing was owned.
    @Test
    func aQuitEndsTheAgentsBlockingAcquisitionWhileTheHolderKeepsTheLock() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        let holder = try await unit.holdLockElsewhere(account.key)
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let recorder = OwnershipRecorder(coordinator, account: account.key)
        let running = time.activity.root("test.coordinator") { await coordinator.run(account) }
        await recorder.waitFor { $0 == .acquiring }

        // Act
        await coordinator.yieldAll(.terminating)
        await running.value
        let heldAfterQuit = try await !unit.lockIsFree(account.key)
        let stateAfterQuit = await coordinator.state(of: account.key)
        holder.release()

        // Assert
        #expect(heldAfterQuit)
        #expect(recorder.history.filter(\.isOwning).isEmpty)
        #expect(stateAfterQuit == .observing(.lowerPriority))
    }

    /// The app holds `app.lock`, so the agent's loop waits for the app to quit. The agent stops while the app keeps
    /// running: the loop returns at once, while `app.lock` is still held, and nothing was owned. A wait that only the
    /// app's quit can end (its `flock` thread awaited by the race) would keep the agent's quit waiting for the app.
    @Test
    func aQuitEndsTheAgentsWaitForTheAppWhileTheAppKeepsRunning() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        let appLock = try await Self.holdAppLock(unit, time: time)
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let recorder = OwnershipRecorder(coordinator, account: account.key)
        let returned = EventLatch()
        let running = time.activity.root("test.coordinator") {
            await coordinator.run(account)
            returned.open()
        }
        await time.settle()
        let waitingForTheApp = time.activity.snapshot?.external ?? []

        // Act
        await coordinator.yieldAll(.terminating)
        await time.settle()
        let returnedWhileTheAppRuns = returned.isOpen
        let appStillRunning = RoleLock.isAppRunning(unit.paths) == .running
        appLock.release()
        await running.value

        // Assert
        #expect(waitingForTheApp.contains(RoleLock.appStandbyWaitSource))
        #expect(returnedWhileTheAppRuns)
        #expect(appStillRunning)
        #expect(recorder.history.filter(\.isOwning).isEmpty)
    }

    /// As above, and the quit comes while the loop's attempt reads the account's registry row (the stage check), before
    /// it starts to wait for the app: the loop still returns at once while the app keeps `app.lock`. A wait that read the
    /// quit only from a signal it subscribed to after the read would miss it and wait for the app to quit.
    @Test
    func aQuitDuringTheAgentsStageCheckEndsItsWaitForTheAppWhileTheAppKeepsRunning() async throws {
        // Arrange
        let time = ManualTimeSource()
        let rowRead = AccountRowReadAction()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource, accountSet: .rowRead(rowRead))
        let account = try await unit.signIn()
        let appLock = try await Self.holdAppLock(unit, time: time)
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let recorder = OwnershipRecorder(coordinator, account: account.key)
        rowRead.during { await coordinator.yieldAll(.terminating) }
        let returned = EventLatch()

        // Act
        let running = time.activity.root("test.coordinator") {
            await coordinator.run(account)
            returned.open()
        }
        await time.settle()
        let returnedWhileTheAppRuns = returned.isOpen
        let appStillRunning = RoleLock.isAppRunning(unit.paths) == .running
        appLock.release()
        await running.value

        // Assert
        #expect(rowRead.actionEnded)
        #expect(rowRead.rowReads == 1)
        #expect(returnedWhileTheAppRuns)
        #expect(appStillRunning)
        #expect(recorder.history.filter(\.isOwning).isEmpty)
    }

    /// Takes `app.lock` as a running app does, for the unit's data root.
    private static func holdAppLock(_ unit: RuntimeUnit, time: ManualTimeSource) async throws -> HeldRoleLock {
        guard case .acquired(let appLock) = await RoleLock.acquireApp(unit.paths, retryFor: .zero, time: time.timeSource) else {
            throw AppLockTaken()
        }
        return appLock
    }

    /// The process quits before an account's loop first reaches the coordinator (a quit right after launch, or an
    /// `accountsChanged` just before it): the loop returns in the actor turn that finds the process quitting, so it has
    /// returned once the tracked tasks settle (a loop that went on would wait at the registry or the lock instead),
    /// it publishes no state, and the lock stays free.
    @Test
    func anAccountLoopStartedAfterTheQuitReturnsWithoutAcquiring() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let account = try await unit.signIn()
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let recorder = OwnershipRecorder(coordinator, account: account.key)
        await coordinator.yieldAll(.terminating)

        // Act
        let returned = EventLatch()
        let running = time.activity.root("test.coordinator") {
            await coordinator.run(account)
            returned.open()
        }
        await time.settle()
        let returnedOnItsOwn = returned.isOpen
        await coordinator.yieldAll(.terminating)
        await running.value
        let lockFree = try await unit.lockIsFree(account.key)

        // Assert
        #expect(returnedOnItsOwn)
        #expect(recorder.history.isEmpty)
        #expect(lockFree)
    }
}

/// `app.lock` was held already when a test took it.
private struct AppLockTaken: Error {}
