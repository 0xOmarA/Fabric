import AppKit
import FabricAccount
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// The bundled agent role on the run's assembled gui-suite bundle, started by launchd (ES-S6 of ES 4.3; PN-P7, BB-A28,
/// PN-S35, PN-S36, DC `agentRunsDataJobInChunksToItsEnd`): the shared executable's headless role owns no window and is no
/// application, refuses malformed role arguments, is replaced before a newer copy migrates, restarts on an update
/// installed in place and runs a data job in chunks to its end. Nothing here has a window or takes focus: the agent's job
/// is a scratch launchd job of the user's session under a tests-channel label, as the acceptance runner's instance jobs
/// are (nothing is registered through Service Management); the account's secrets stay in the root's keychain file; the
/// copy's identifier holds no notification permission, so nothing the agent posts reaches the screen. The system step of
/// every check runs them. The censuses of the agent's heap and threads, which attach to it, are `AgentBundleGuiTests`',
/// which only the owner runs.
///
/// The bundled agent runs on the system clocks, so the waits are `BundledAgentScenario`'s, on the process launchd started.
@Suite(.scratchDirectory, .serialized)
struct BundledAgentTests {
    /// ES-S6 and PN-P7's window facts (it replaces `headlessRoleFootprintStaysSmall`, whose footprint figures are
    /// `AgentBundleGuiReportTests/headlessRoleFootprintReport`'s): owning the account and caught up, the bundled agent
    /// owns no window and is no application LaunchServices knows (it never creates `NSApplication`), so it keeps no Dock
    /// tile running and receives no Finder, Dock or quit request; the production probe still confirms it as the headless
    /// role from the kernel. PN-P7's censuses are `headlessRoleHoldsNoAppOnlyStateIdleAndAfterACatchUp`.
    @Test func headlessRoleOwnsNoWindowAndIsNoApplication() async throws {
        // Arrange
        let expected = ProbedProcess.headlessRole

        // Act
        let observed = try await BundledAgentScenario.with { context in
            try await context.waitUntilCaughtUp()
            let pid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            return HeadlessFacts(
                application: NSRunningApplication(processIdentifier: pid) != nil, windows: AgentWindows.count(of: pid),
                probed: await BundleProbe(app: context.bundle.app).identify(pid: pid))
        }

        // Assert
        #expect(!observed.application)
        #expect(observed.windows == 0)
        #expect(observed.probed == expected)
    }

    /// BB-A28's role refusals, bundle variant: the bundle's executable started with a malformed role argument, on a data
    /// root and keychain run of its own (without them every test copy refuses to start before it reads its role,
    /// `SuiteIsolation`, with `EX_CONFIG`), exits with `EX_USAGE`, logs one fault and shows no window.
    @Test func bundledExecutableRefusesMalformedRoleArguments() async throws {
        // Arrange
        let bundle = try GuiAgentBundle.assemble()
        defer { AppBundleRig.unregister(bundle) }
        let malformed = ["--role agent", "--fabric-role agent", "--fabric-role=Agent"]

        // Act
        let refusals = try malformed.map { try RoleRefusal.run(bundle.app, argument: $0) }

        // Assert
        #expect(refusals.map(\.status) == [EX_USAGE, EX_USAGE, EX_USAGE])
        #expect(refusals.map(\.faults) == [1, 1, 1])
        #expect(refusals.map(\.windows) == [0, 0, 0])
    }

    /// An unisolated test bundle exits before parsing even an invalid role. The same arguments reach
    /// role parsing once both a scratch data directory and a scratch keychain namespace are present.
    @Test func suiteIsolationPrecedesRoleSelection() throws {
        // Arrange
        let bundle = try GuiAgentBundle.assemble()
        defer { AppBundleRig.unregister(bundle) }
        let malformed = "--fabric-role=invalid"

        // Act
        let unisolated = try RoleRefusal.run(bundle.app, argument: malformed, keychainRun: "")
        let isolated = try RoleRefusal.run(bundle.app, argument: malformed)

        // Assert
        #expect(unisolated.status == EX_CONFIG)
        #expect(isolated.status == EX_USAGE)
        #expect(unisolated.windows == 0 && isolated.windows == 0)
    }

    /// PN-S36 `agentNoticesAnUpdateOnDisk`, primary branch `restartOnUpdate` (F-PN22): a new `FabricBuildID` installed in
    /// the bundle on disk makes the running agent exit 0 at once, and launchd's `KeepAlive` starts an agent of the disk
    /// build, which owns the account again; how long that takes (20 s with the 10 s throttle, F-PN28) is
    /// `AgentBundleGuiReportTests/agentRestartOnUpdateReport`'s figure. Weaker oracle: whether the old agent posted a
    /// notice is not observable from the test process, which cannot list the bundle's notifications.
    @Test func agentNoticesAnUpdateOnDisk() async throws {
        // Arrange
        let exitStatus: Int32 = 0

        // Act
        let observed = try await BundledAgentScenario.with(keepAlive: true) { context in
            let oldPid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            let update = try context.bundle.installUpdateInPlace()
            let newPid = try await context.root.waitForPhase(.running, build: update, timeout: .seconds(60))
            try await context.waitUntilOwning()
            return UpdateRun(oldPid: oldPid, newPid: newPid, oldAlive: kill(oldPid, 0) == 0, lastExit: try LaunchdJobs.lastExitCode(context.job))
        }

        // Assert
        #expect(observed.newPid != observed.oldPid)
        #expect(!observed.oldAlive)
        #expect(observed.lastExit == exitStatus)
    }

    /// PN-S35 `oldAgentIsReplacedBeforeMigration`: a newer copy's registrar, holding `app.lock`, finds the stamp of the
    /// old copy, writes its own, unregisters the old job (its agent exits before anything else runs) and registers its
    /// own, whose agent of the new build is verified `running`; once `app.lock` is released the new agent owns the
    /// account. Weaker oracle: no migration exists between two assemblies of one source, so "migration runs once" and
    /// "an old build that acquires fails before writing" are covered by the stores' schema tests, not here.
    @Test func oldAgentIsReplacedBeforeMigration() async throws {
        // Arrange
        let newer = try GuiAgentBundle.assemble()

        // Act
        let observed = try await BundledAgentScenario.with(keepAlive: true) { context in
            let oldPid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            let paths = FabricPaths(root: context.root.root)
            guard case .acquired(let appLock) = await RoleLock.acquireApp(paths, retryFor: .seconds(5), time: .system) else {
                throw AgentRigError.tool("app.lock could not be taken")
            }
            let newJob = try AgentJob(bundle: newer, root: context.root.root, keychainRun: AgentRoot.keychainRun, keepAlive: true)
            defer { newJob.stop() }
            let launchd = LaunchctlRegistration(current: context.job, replacement: newJob)
            let registrar = AgentRegistrar(
                registration: launchd, preferences: try await DevicePreferences.open(paths, profile: .host, signals: LocalOnlySignals()),
                accounts: try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: LocalOnlySignals(), modules: try .registryWithDevicePreference),
                agentStatus: try await AgentStatusStore.open(paths, profile: .host), probe: BundleProbe(app: newer.app),
                own: RegistrationStamp(build: newer.build, path: BundlePath(newer.app)), time: .system)
            let state = try await registrar.reconcile()
            let oldAliveAfterReplacement = kill(oldPid, 0) == 0
            appLock.release()
            try await context.waitUntilOwning()
            return ReplacementRun(state: state, calls: launchd.calls, oldAlive: oldAliveAfterReplacement, ownerBuild: try await context.root.status())
        }

        // Assert
        guard case .running(let instance) = observed.state, case .reported(let row) = observed.ownerBuild else {
            Issue.record(Comment(rawValue: "the new agent was not verified: " + String(describing: observed.state)))
            return
        }
        #expect(instance.build == newer.build)
        #expect(row.build == newer.build)
        #expect(observed.calls == ["unregister", "register"])
        #expect(!observed.oldAlive)
    }

    /// DC `agentRunsDataJobInChunksToItsEnd` (DC 2.6, 5.5; R3-PERFORMANCE-09; it replaces `agentRunsDataJobWithinFootprint`,
    /// whose footprint samples are `AgentBundleGuiReportTests/dataJobFootprintReport`'s): the bundled agent, started with
    /// `FABRIC_DATA_JOB=footprint` so its accounts register the suite fixture migration (this build releases none), owns a
    /// store filled by a catch-up of 10,000 sent events whose fixture job was started as a schema step starts one, and
    /// runs the `anyOwner` job in bounded chunks to its end while it owns the account. The store holds what the catch-up
    /// kept (a limited sync keeps each room's newest page, not every event sent), so the check asks for more events than
    /// one chunk (`SuiteFootprintMigration.chunkSize`, 200): the job then needs several chunks to end. Weaker oracle: the
    /// job is a fixture that reads each chunk's events and writes only its cursor, the shape of a released transform's
    /// reads.
    @Test func agentRunsDataJobInChunksToItsEnd() async throws {
        // Arrange
        let oneChunk: Int64 = 200

        // Act
        let observed = try await BundledAgentScenario.with(environment: ["FABRIC_DATA_JOB": "footprint"]) { context in
            let start = try await DataJobProbe.prepare(context)
            try await context.waitUntilDataJobEnds()
            return DataJobRun(total: start.total, finished: try !DataJobProbe.isRunning(start.store))
        }

        // Assert
        #expect(observed.total > oneChunk, "the store held \(observed.total) events")
        #expect(observed.finished)
    }
}
