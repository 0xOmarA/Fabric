import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// A quit always ends the coordinator's loops (backbone 3.3, PN 1.3.2): a wait for a lock another process keeps
/// returns at once, in the app's wait for a yield and in the agent's blocking acquisition, and a quit that comes
/// before an account's loop first reaches the coordinator keeps that loop from ever acquiring. Every clock is a manual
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
