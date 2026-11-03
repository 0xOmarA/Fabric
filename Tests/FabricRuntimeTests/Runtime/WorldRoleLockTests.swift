import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// A role lock (`agent.lock`, `app.lock`) taken inside a crash world is recorded in that world (`CrashScope.hold(_:)`,
/// debug builds), so abandoning the world, which is how an in-process rig member stands for a process that died,
/// releases it at that instant, as the kernel releases a dead process's locks (CR-W13-104).
@Suite(.scratchDirectory)
struct WorldRoleLockTests {
    /// The agent lock taken in a world is its one held lock; while the holder still has it, a second agent is refused,
    /// and the instant the world is abandoned the next agent takes the lock.
    @Test func agentLockTakenInAWorldIsFreeTheInstantTheWorldIsAbandoned() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "world-role-lock")
        let paths = FabricPaths(root: root)
        let scope = CrashScope(world: root)
        let first = await CrashPoints.withScope(scope) { await RoleLock.acquireAgent(paths) }
        let refused = await RoleLock.acquireAgent(paths)
        let heldBefore = scope.heldLocks

        // Act
        scope.abandon()
        let next = await RoleLock.acquireAgent(paths)

        // Assert
        #expect(heldBefore == 1)
        #expect(scope.heldLocks == 0)
        guard case .heldByAnotherInstance = refused, case .acquired(let held) = first, case .acquired(let successor) = next else {
            Issue.record("expected the first and next agents to acquire and the second to be refused")
            return
        }
        #expect(!held.isHeldInWorld)
        #expect(successor.isHeldInWorld)
    }

    /// A task of a world that was already abandoned takes no role lock (`ENOLCK`, the lock given back at once), so the
    /// next agent outside the world takes it.
    @Test func agentLockAttemptInAnAbandonedWorldIsRefused() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "world-dead-role-lock")
        let paths = FabricPaths(root: root)
        let scope = CrashScope(world: root)
        scope.abandon()

        // Act
        let dead = await CrashPoints.withScope(scope) { await RoleLock.acquireAgent(paths) }
        let next = await RoleLock.acquireAgent(paths)

        // Assert
        guard case .failed(let code) = dead, case .acquired(let successor) = next else {
            Issue.record("expected the dead world refused and the next agent to acquire")
            return
        }
        #expect(code == ENOLCK)
        #expect(successor.isHeldInWorld)
    }
}
