import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import Testing

/// A quit always ends the coordinator's loops (backbone 3.3, PN 1.3.2): a wait for a lock another process keeps
/// returns at once, in the app's wait for a yield and in the agent's blocking acquisition, and a quit that comes
/// before an account's loop first reaches the coordinator keeps that loop from ever acquiring. A loop that does not
/// return is ended by the time limit, which releases the other holder, so the run finishes and the assertions fail.
@Suite(.scratchDirectory)
struct OwnershipQuitTests {
    /// Another process holds the lock and never yields (a stopped agent); the app waits for the yield. The app quits:
    /// the account's loop returns while the other process still holds the lock, and nothing was owned.
    @Test(.timeLimit(.minutes(1)))
    func quitEndsAppWaitForYieldWhileHolderKeepsLock() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make()
        let account = try await unit.signIn()
        let holder = try await unit.holdLockElsewhere(account.key)
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let recorder = OwnershipRecorder(coordinator, account: account.key)
        let running = Task { await coordinator.run(account) }
        await recorder.waitFor { $0 == .observing(.waitingForYield) }

        // Act
        await coordinator.yieldAll(.terminating)
        await withTaskCancellationHandler {
            await running.value
        } onCancel: {
            holder.release()
        }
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
    @Test(.timeLimit(.minutes(1)))
    func quitEndsAgentBlockingAcquireWhileHolderKeepsLock() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make(role: .agent)
        let account = try await unit.signIn()
        let holder = try await unit.holdLockElsewhere(account.key)
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let recorder = OwnershipRecorder(coordinator, account: account.key)
        let running = Task { await coordinator.run(account) }
        await recorder.waitFor { $0 == .acquiring }

        // Act
        await coordinator.yieldAll(.terminating)
        await withTaskCancellationHandler {
            await running.value
        } onCancel: {
            holder.release()
        }
        let heldAfterQuit = try await !unit.lockIsFree(account.key)
        let stateAfterQuit = await coordinator.state(of: account.key)
        holder.release()

        // Assert
        #expect(heldAfterQuit)
        #expect(recorder.history.filter(\.isOwning).isEmpty)
        #expect(stateAfterQuit == .observing(.lowerPriority))
    }

    /// The process quits before an account's loop first reaches the coordinator (a quit right after launch, or an
    /// `accountsChanged` just before it): the loop returns before it publishes any state, and the lock stays free.
    @Test(.timeLimit(.minutes(1)))
    func quitBeforeAccountLoopStartsNeverAcquires() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make()
        let account = try await unit.signIn()
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let recorder = OwnershipRecorder(coordinator, account: account.key)
        await coordinator.yieldAll(.terminating)

        // Act
        let first = await withTaskGroup(of: LoopRace.self) { group in
            group.addTask {
                await coordinator.run(account)
                return .returned
            }
            group.addTask {
                await recorder.waitFor { $0 != .observing(.lowerPriority) }
                return .acquisitionStarted
            }
            let first = await group.next() ?? .returned
            group.cancelAll()
            if case .acquisitionStarted = first {
                await coordinator.yieldAll(.terminating)
            }
            return first
        }
        let lockFree = try await unit.lockIsFree(account.key)

        // Assert
        #expect(first == .returned)
        #expect(recorder.history.isEmpty)
        #expect(lockFree)
    }
}

/// What came first after a quit: the loop's return or its first acquisition step.
private enum LoopRace: Sendable, Equatable {
    /// `run(_:)` returned.
    case returned
    /// The loop published a state other than its initial one.
    case acquisitionStarted
}
