@testable import FabricAgentRole
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// A second agent instance (launchd starting the new build while the old agent still finishes, U-C-6) takes
/// `agent.lock` before anything else: while another instance holds it, it opens no store as a writer, deletes no
/// activation request and starts no listener, and exits.
@Suite(.scratchDirectory)
struct AgentLockFirstTests {
    /// A pending activation request survives a second instance's start, and agent access's listener is never started.
    @Test @MainActor func aSecondInstanceTouchesNothingBeforeItHasTheLock() async throws {
        // Arrange
        let starts = StartCount()
        let system = try TestAgentSystem.make(named: "lock-first", starts: starts)
        let paths = try system.options.paths()
        let store = try await AgentStatusStore.open(paths, profile: .host)
        let pending = try await store.appendActivation(ActivationURL(.healthFix(.agent)))
        let running = await RoleLock.acquireAgent(paths)

        // Act
        let status = await AgentComposition().run(system)
        let left = try await store.activations(after: ActivationSequence(value: 0))
        if case .acquired(let lock) = running {
            lock.release()
        }

        // Assert
        #expect(status == EXIT_SUCCESS)
        #expect(left.map(\.seq) == [pending])
        #expect(starts.count == 0)
    }

    /// The lock the role takes before it composes is the one the lifecycle's startup asks for again: the second take in
    /// the same instance answers `acquired` without taking the file again, while another instance's lock over the same
    /// root is refused for as long as the first is held. Fails on a take that locks the file again (deliberate mistake 2),
    /// which would make every agent refuse itself and exit at its own startup.
    @Test func theLockTakenFirstIsTheOneTheLifecycleHolds() async throws {
        // Arrange
        let system = try TestAgentSystem.make(named: "lock-retake", starts: StartCount())
        let paths = try system.options.paths()
        let lock = AgentRoleLock(paths: paths)

        // Act
        let first = await lock.take()
        let again = await lock.take()
        let other = await AgentRoleLock(paths: paths).take()

        // Assert
        #expect(first == .acquired)
        #expect(again == .acquired)
        #expect(other == .heldByAnotherInstance)
    }
}
