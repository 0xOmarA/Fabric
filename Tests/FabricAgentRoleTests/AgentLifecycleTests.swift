import FabricAgentRole
import FabricNotify
import FabricRuntime
import Testing

/// The headless role's phases (PN 1.2.4, 1.13): a singleton that runs only while wanted and the registered copy, idles
/// without unregistering when another copy is registered, unregisters its own job only when delivery is not wanted,
/// stops on `SIGTERM` and on an update on disk, and never acts on a standing it could not read.
@Suite(.timeLimit(.minutes(1)))
struct AgentLifecycleTests {
    /// A wanted agent runs one runtime and, at `SIGTERM`, records `stopping` and waits for the runtime to end.
    @Test func wantedAgentRunsUntilTerminateThenStopsItsRuntime() async {
        // Arrange
        let rig = LifecycleRig([.read(.wanted)])

        // Act
        let exit = await rig.run([.terminate])

        // Assert
        #expect(exit == .terminated)
        #expect(await rig.recorder.phases == ["launching", "running", "stopping"])
        #expect(rig.runtimes.events == ["started", "stopped", "ran"])
        #expect(rig.registration.recorded.isEmpty)
    }

    /// An agent whose bundle path is not the stamp's idles: it owns nothing and never calls `unregister()`, even when
    /// the standing is read again (R3-NOTIFICATIONS-01).
    @Test func agentOfAnotherCopyIdlesAndNeverUnregisters() async {
        // Arrange
        let rig = LifecycleRig([.read(.dormant(.notTheRegisteredCopy))])

        // Act
        let exit = await rig.run([.standingMayHaveChanged, .standingMayHaveChanged, .terminate])

        // Assert
        #expect(exit == .terminated)
        #expect(await rig.recorder.phases == ["launching", "dormant(notTheRegisteredCopy)", "stopping"])
        #expect(rig.runtimes.events.isEmpty)
        #expect(rig.registration.recorded.isEmpty)
    }

    /// When background delivery is not wanted the agent records its dormancy and unregisters its own job once.
    @Test(arguments: [AgentDormancy.userTurnedOff, .noAccounts])
    func unwantedAgentUnregistersItsOwnJobOnce(reason: AgentDormancy) async {
        // Arrange
        let rig = LifecycleRig([.read(.dormant(reason))])

        // Act
        let exit = await rig.run([.standingMayHaveChanged, .terminate])

        // Assert
        #expect(exit == .terminated)
        #expect(await rig.recorder.phases == ["launching", AgentPhase.dormant(reason).name, "stopping"])
        #expect(rig.registration.recorded == ["unregister"])
        #expect(rig.runtimes.events.isEmpty)
    }

    /// A dormant agent starts a runtime when a re-read after `agentStatusChanged` shows it wanted.
    @Test func dormantAgentStartsWhenAReReadShowsItWanted() async {
        // Arrange
        let rig = LifecycleRig([.read(.dormant(.notTheRegisteredCopy)), .read(.dormant(.notTheRegisteredCopy)), .read(.wanted)])

        // Act
        let exit = await rig.run([.standingMayHaveChanged, .terminate])

        // Assert
        #expect(exit == .terminated)
        #expect(await rig.recorder.phases == ["launching", "dormant(notTheRegisteredCopy)", "running", "stopping"])
        #expect(rig.runtimes.events == ["started", "stopped", "ran"])
        #expect(rig.registration.recorded.isEmpty)
    }

    /// A running agent that reads another copy's stamp stops its runtime before it records the dormancy, and a later
    /// wanted read starts a new runtime.
    @Test func runningAgentStopsItsRuntimeWhenAnotherCopyIsRegistered() async {
        // Arrange
        let rig = LifecycleRig([.read(.wanted), .read(.wanted), .read(.dormant(.notTheRegisteredCopy)), .read(.wanted)])

        // Act
        let exit = await rig.run([.standingMayHaveChanged, .standingMayHaveChanged, .terminate])

        // Assert
        #expect(exit == .terminated)
        #expect(await rig.recorder.phases == ["launching", "running", "dormant(notTheRegisteredCopy)", "running", "stopping"])
        #expect(rig.runtimes.events == ["started", "stopped", "ran", "started", "stopped", "ran"])
        #expect(rig.registration.recorded.isEmpty)
    }

    /// A registry that cannot be read never makes the agent unregister or run: it stays as it was.
    @Test func unreadableStandingNeitherUnregistersNorRuns() async {
        // Arrange
        let rig = LifecycleRig([.unreadable])

        // Act
        let exit = await rig.run([.standingMayHaveChanged, .terminate])

        // Assert
        #expect(exit == .terminated)
        #expect(await rig.recorder.phases == ["launching", "stopping"])
        #expect(rig.registration.recorded.isEmpty)
        #expect(rig.runtimes.events.isEmpty)
        #expect(await rig.standing.reads == 3)
    }

    /// Another build on disk (an update installed in place) stops the agent at once, so launchd starts the new
    /// executable (PN 1.4, `restartOnUpdate`); the disk build is recorded first.
    @Test func updateOnDiskStopsTheAgentAndRecordsTheDiskBuild() async {
        // Arrange
        let update = BuildStamp(bytes: Array(repeating: 2, count: 16))
        let rig = LifecycleRig([.read(.wanted)], disk: .read(update))

        // Act
        let exit = await rig.run([.diskChanged, .terminate])

        // Assert
        #expect(exit == .updated)
        #expect(await rig.recorder.diskBuilds == [update])
        #expect(await rig.recorder.phases == ["launching", "running", "stopping"])
        #expect(rig.runtimes.events == ["started", "stopped", "ran"])
    }

    /// A bundle swapped by rename sends the vnode watch no event; the next safety pass reads the disk anyway and the
    /// other build stops the agent (PN 1.4, PN-S36), while a safety pass that finds the running build changes nothing.
    @Test func safetyPassFindsAnUpdateTheWatchNeverReported() async {
        // Arrange
        let update = BuildStamp(bytes: Array(repeating: 3, count: 16))
        let swapped = LifecycleRig([.read(.wanted)], disk: .read(update))
        let unchanged = LifecycleRig([.read(.wanted)])

        // Act
        let swappedExit = await swapped.run([.safetyPassRan, .terminate])
        let unchangedExit = await unchanged.run([.safetyPassRan, .terminate])

        // Assert
        #expect(swappedExit == .updated)
        #expect(await swapped.recorder.diskBuilds == [update])
        #expect(await swapped.recorder.phases == ["launching", "running", "stopping"])
        #expect(swapped.runtimes.events == ["started", "stopped", "ran"])
        #expect(unchangedExit == .terminated)
        #expect(await unchanged.recorder.diskBuilds == [LifecycleRig.running])
    }

    /// A change of `Info.plist` that keeps the running build, or that cannot be read yet, keeps the agent running.
    @Test func unchangedOrUnreadableDiskBuildKeepsTheAgentRunning() async {
        // Arrange
        let same = LifecycleRig([.read(.wanted)], disk: .read(LifecycleRig.running))
        let unreadable = LifecycleRig([.read(.wanted)], disk: .unreadable)

        // Act
        let sameExit = await same.run([.diskChanged, .terminate])
        let unreadableExit = await unreadable.run([.diskChanged, .terminate])

        // Assert
        #expect(sameExit == .terminated)
        #expect(unreadableExit == .terminated)
        #expect(await same.recorder.diskBuilds == [LifecycleRig.running])
        #expect(await unreadable.recorder.diskBuilds.isEmpty)
    }

    /// A second instance (a stray manual start) finds `agent.lock` held and exits without writing any status.
    @Test func secondInstanceExitsWithoutWritingAnyStatus() async {
        // Arrange
        let rig = LifecycleRig([.read(.wanted)], lock: .heldByAnotherInstance)

        // Act
        let exit = await rig.run([.terminate])

        // Assert
        #expect(exit == .duplicateInstance)
        #expect(await rig.recorder.phases.isEmpty)
        #expect(rig.runtimes.events.isEmpty)
    }

    /// A runtime that cannot be composed leaves the agent owning nothing; the next wanted read tries again.
    @Test func runtimeThatCannotBeComposedIsRetriedAtTheNextRead() async {
        // Arrange
        let rig = LifecycleRig([.read(.wanted)], runtimes: CountingRuntimes(.refuses))

        // Act
        let exit = await rig.run([.standingMayHaveChanged, .terminate])

        // Assert
        #expect(exit == .terminated)
        #expect(await rig.recorder.phases == ["launching", "stopping"])
        #expect(rig.runtimes.events == ["refused", "refused"])
    }
}
