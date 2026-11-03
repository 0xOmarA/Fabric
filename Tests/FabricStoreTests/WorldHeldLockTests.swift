import FabricCore
@testable import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// An `owner.lock` a lease holds is recorded in the crash world of the task that acquired it (`CrashScope.hold(_:)`,
/// debug builds), so abandoning that world, which is how an in-process rig member stands for a process that died,
/// releases the lock at that instant as the kernel releases a dead process's locks (CR-W13-104); a task of an abandoned
/// world takes no lock at all, so it never bumps a generation.
@Suite(.scratchDirectory)
struct WorldHeldLockTests {
    /// A lease acquired inside a world is that world's one held lock; the instant the world is abandoned the lock is
    /// free, while the lease value still exists, and another acquirer takes the store at once with the next generation.
    @Test func leaseAcquiredInAWorldIsFreeTheInstantTheWorldIsAbandoned() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "world-lease")
        let store = StoreLocation(root: FabricPaths(root: root), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let modules = try SchemaModuleSet.accountStore([ProbeModule.self])
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let scope = CrashScope(world: root)

        // Act
        let run = try await CrashPoints.withScope(scope) { () async throws -> AbandonedLeaseRun in
            let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .host, wait: .immediate)
            let heldBefore = scope.heldLocks
            scope.abandon()
            let successor = try await Task.detached {
                try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate).generation
            }.value
            return AbandonedLeaseRun(heldBefore: heldBefore, heldAfter: scope.heldLocks, abandoned: lease.generation, successor: successor)
        }

        // Assert
        #expect(run.heldBefore == 1)
        #expect(run.heldAfter == 0)
        #expect(run.abandoned == (try OwnershipGeneration(1)))
        #expect(run.successor == (try OwnershipGeneration(2)))
    }

    /// An acquisition by a task of a world that was already abandoned (a dead member's retry) is refused (`ENOLCK`, a lock
    /// failure) after taking the lock, which it gives back at once: the store's generation is not bumped and the next acquirer
    /// gets the first generation.
    @Test func acquisitionInAnAbandonedWorldIsRefusedAndBumpsNothing() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "world-dead-lease")
        let store = StoreLocation(root: FabricPaths(root: root), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let modules = try SchemaModuleSet.accountStore([ProbeModule.self])
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let scope = CrashScope(world: root)
        scope.abandon()

        // Act
        let refusal = await CrashPoints.withScope(scope) { () async -> OwnershipFailure? in
            do throws(OwnershipFailure) {
                _ = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .host, wait: .immediate)
                return nil
            } catch {
                return error
            }
        }
        let successor = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)

        // Assert
        #expect(refusal == .store(.io(code: FileOperation.lock.sqliteExtendedCode)))
        #expect(successor.generation == (try OwnershipGeneration(1)))
        #expect(scope.heldLocks == 0)
    }
}

/// What a lease abandoned with its world saw.
private struct AbandonedLeaseRun {
    /// The world's held locks while the lease was held.
    let heldBefore: Int
    /// The world's held locks after the abandon.
    let heldAfter: Int
    /// The generation of the abandoned world's lease.
    let abandoned: OwnershipGeneration
    /// The generation the successor acquired, the lease value of the dead world still in scope.
    let successor: OwnershipGeneration
}
