import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The hand-over between the app's and the agent's production process runtimes on one data root and one manual time
/// source (backbone 3.2, 3.3; PN 1.3.3): the app's yield request makes the owning agent release, with its byte-less long
/// poll cancelled, and the app owns with the next generation; once the app's process ends, the agent standing by owns
/// with the generation after that. Every lease wait on the way is a tracked wait or a declared external one (CR-W13-57),
/// so the test follows each step by the ownership changes alone, with no clock read.
@Suite(.scratchDirectory)
struct RuntimeHandoverTests {
    /// The agent owns a signed-in account whose store finished its first sync (the agent owns only an initialised store);
    /// the app launches (its role lock taken first, as the host takes it), asks the agent to yield and owns at the
    /// agent's generation plus one while the agent observes at lower priority; the app quits and its role lock is
    /// released, and the agent owns again at the app's generation plus one.
    @Test func appOwnsAtTheAgentsNextGenerationAndTheStandingByAgentOwnsAtTheOneAfterOnceTheAppEnds() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let agent = try unit.processRuntime()
        let app = try ProcessRuntime(environment: unit.otherProcess(role: .app), agentStatus: .none, logouts: unit.logouts)
        let agentStates = OwnershipRecorder(agent.coordinator, account: account.key)
        let appStates = OwnershipRecorder(app.coordinator, account: account.key)
        let agentRunning = time.activity.root("test.agent") { await agent.run() }
        await agentStates.waitForOwning()
        await time.settle()
        let cancelledWhileTheAgentOwned = unit.server.cancelledByYield
        let appLock = try #require(await RoleLock.acquireApp(unit.paths, retryFor: .zero, time: time.timeSource).heldLock)

        // Act
        let appRunning = time.activity.root("test.app") { await app.run() }
        await appStates.waitForOwning()
        await agentStates.waitFor { $0 == .observing(.lowerPriority) }
        let cancelledByTheYield = unit.server.cancelledByYield
        await app.quit(.terminating)
        await appRunning.value
        appLock.release()
        let agentHistory = await agentStates.waitForOwning(times: 2)
        await agent.quit(.terminating)
        await agentRunning.value

        // Assert
        let agentGenerations = agentHistory.compactMap(\.ownedGeneration)
        let appGenerations = appStates.history.compactMap(\.ownedGeneration)
        #expect(appGenerations.count == 1)
        #expect(agentGenerations.count == 2)
        #expect(appGenerations.first?.value == agentGenerations.first.map { $0.value + 1 })
        #expect(agentGenerations.last?.value == appGenerations.first.map { $0.value + 1 })
        #expect(agentHistory.contains(.yielding(.requested)))
        #expect(cancelledWhileTheAgentOwned == 0)
        #expect(cancelledByTheYield > 0)
    }
}

extension RoleLockAttempt {
    /// The held lock of an `acquired` attempt, nil when the lock was held elsewhere or could not be taken.
    fileprivate var heldLock: HeldRoleLock? {
        if case .acquired(let lock) = self {
            return lock
        }
        return nil
    }
}

extension OwnershipState {
    /// The generation of an `owning` state, nil for every other state.
    fileprivate var ownedGeneration: OwnershipGeneration? {
        if case .owning(let generation) = self {
            return generation
        }
        return nil
    }
}
