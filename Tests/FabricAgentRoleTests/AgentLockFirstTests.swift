@testable import FabricAgentRole
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// A second agent instance (launchd starting the new build while the old agent still finishes, U-C-6) takes
/// `agent.lock` before anything else: while another instance holds it, it opens no store as a writer, deletes no
/// activation request and starts no listener, and exits.
@Suite(.scratchDirectory)
struct AgentLockFirstTests {
    @Test @MainActor func theRoleHoldsTheLockThroughItsRunAndReleasesItOnExit() async throws {
        let clock = ManualTimeSource()
        let starts = CountWaiters()
        let system = try TestAgentSystem.make(named: "role-lock", starts: starts, clock: clock)
        let paths = try system.options.paths()
        let owner = AgentComposition()
        let running = clock.activity.root("test.owner") { await owner.run(system) }
        await starts.wait(atLeast: 1)

        #expect(starts.count == 1)
        if case .heldByAnotherInstance = await RoleLock.acquireAgent(paths) {
            #expect(await AgentComposition().run(system) == EXIT_SUCCESS)
            #expect(starts.count == 1)
        } else {
            Issue.record("the running role lost its lock")
        }
        owner.stop()
        #expect(await running.value == EXIT_SUCCESS)
        guard case .acquired(let lock) = await RoleLock.acquireAgent(paths) else {
            Issue.record("the lock outlived the role")
            return
        }
        lock.release()
    }

    /// A pending activation request survives a second instance's start, and agent access's listener is never started.
    @Test @MainActor func aSecondInstanceTouchesNothingBeforeItHasTheLock() async throws {
        let starts = CountWaiters()
        let system = try TestAgentSystem.make(named: "lock-first", starts: starts)
        let paths = try system.options.paths()
        let store = try await AgentStatusStore.open(paths, profile: .host)
        let pending = try await store.appendActivation(ActivationURL(.healthFix(.agent)))
        let running = await RoleLock.acquireAgent(paths)

        let status = await AgentComposition().run(system)
        let left = try await store.activations(after: ActivationSequence(value: 0))
        if case .acquired(let lock) = running {
            lock.release()
        }

        #expect(status == EXIT_SUCCESS)
        #expect(left.map(\.seq) == [pending])
        #expect(starts.count == 0)
    }
}
