import AppKit
import FabricAccount
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The bundled agent role on the single production bundle, started by launchd (ES-S6 of ES 4.3; PN-P7, BB-A28, PN-S35,
/// PN-S36, DC `agentRunsDataJobWithinFootprint`): footprint and dirty memory of the shared executable's headless role,
/// no app-only state, the role refusals of the dispatcher, the replacement of an old agent, the restart on an update
/// installed in place and a data job run within the footprint budget.
///
/// The `gui` suite runs them (`scripts/test.sh gui --opt-in`, the owner at the Mac); everywhere else they are skipped.
@Suite(.scratchDirectory, .serialized, .reservedServerSlots(1), .timeLimit(.minutes(60)), .enabled(if: GuiSuite.isOptedIn))
struct AgentBundleGuiTests {
    /// PN-P7 `headlessRoleFootprintStaysSmall` with ES-S6's additions: idle the agent's footprint stays under 25 MB and
    /// under 40 MB after a 10,000-event catch-up, the dirty memory of WebRTC and the UI frameworks it maps but never uses
    /// stays under 3 MB, it owns no window and its activation policy is `.prohibited`.
    @Test func headlessRoleFootprintStaysSmall() async throws {
        // Arrange
        let megabyte: Int64 = 1_024 * 1_024

        // Act
        let measured = try await BundledAgentScenario.with { context in
            try await context.waitUntilCaughtUp()
            let idlePid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            let idle = try AgentFootprint.measure(idlePid)
            let policy = NSRunningApplication(processIdentifier: idlePid)?.activationPolicy
            let windows = AgentWindows.count(of: idlePid)
            context.job.stop()
            let creator = try await context.scenario.instance.registerUser(prefix: "catchup")
            let rooms = try await CatchUpRooms.create(10, scenario: context.scenario, creator: creator, user: context.account.user)
            try await CatchUpRooms.send(1_000, to: rooms, scenario: context.scenario, creator: creator)
            try context.job.start()
            let caughtUpPid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            try await context.waitUntilOwning()
            try await context.waitUntilCaughtUp()
            return FootprintRun(idle: idle, afterCatchUp: try AgentFootprint.measure(caughtUpPid), policy: policy, windows: windows)
        }

        // Assert
        #expect(measured.idle.mapsWebRTC)
        #expect(measured.idle.bytes < 25 * megabyte)
        #expect(measured.idle.attributedDirtyBytes < 3 * megabyte)
        #expect(measured.afterCatchUp.bytes < 40 * megabyte)
        #expect(measured.afterCatchUp.attributedDirtyBytes < 3 * megabyte)
        #expect(measured.policy == .prohibited)
        #expect(measured.windows == 0)
    }

    /// BB-A28 `agentRoleOfTheSharedBinaryCreatesNoAppOnlyState`, bundle variant: owning the account through 10 minutes
    /// of nio traffic, the agent stays within the 40 MB budget, its heap holds no WebRTC, AVFoundation, AVKit,
    /// QuickLookUI, SwiftUI hosting, window or view object and no thread carries a WebRTC, media or Core Animation render
    /// name; the bundle's executable started with a malformed role argument exits with `EX_USAGE`, logs one fault and
    /// shows no window. The bundle is signed `--debuggable` (CR-W12-88): `heap` reads only the readonly memory of a
    /// hardened process without `get-task-allow`, and `AppOnlyState` fails a report that read nothing of the agent, so
    /// an empty answer means the agent holds no such object.
    @Test func agentRoleOfTheSharedBinaryCreatesNoAppOnlyState() async throws {
        // Arrange
        let megabyte: Int64 = 1_024 * 1_024
        let malformed = ["--role agent", "--fabric-role agent", "--fabric-role=Agent"]

        // Act
        let observed = try await BundledAgentScenario.with(signing: .debuggable) { context in
            let peer = try await context.scenario.peer("traffic")
            let room = try await context.scenario.sharedRoom(context.account, with: peer, encryption: .encrypted)
            let pid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            var peak: Int64 = 0
            let end = ContinuousClock.now + .seconds(600)
            var sent = 0
            while ContinuousClock.now < end {
                _ = try await peer.sendText("traffic \(sent)", to: room)
                sent += 1
                if sent % 30 == 0 {
                    peak = max(peak, try AgentFootprint.measure(pid).bytes)
                }
                try await Task.sleep(for: .seconds(2))
            }
            peak = max(peak, try AgentFootprint.measure(pid).bytes)
            let refusals = try malformed.map { try RoleRefusal.run(context.bundle.app, argument: $0) }
            return OwnershipRun(
                peak: peak, appOnlyObjects: try AppOnlyState.heapObjects(of: pid), appOnlyThreads: try AppOnlyState.threadNames(of: pid),
                refusals: refusals)
        }

        // Assert
        #expect(observed.peak < 40 * megabyte)
        #expect(observed.appOnlyObjects.isEmpty)
        #expect(observed.appOnlyThreads.isEmpty)
        #expect(observed.refusals.map(\.status) == [EX_USAGE, EX_USAGE, EX_USAGE])
        #expect(observed.refusals.map(\.faults) == [1, 1, 1])
        #expect(observed.refusals.map(\.windows) == [0, 0, 0])
    }

    /// PN-S36 `agentNoticesAnUpdateOnDisk`, primary branch `restartOnUpdate` (F-PN22): a new `FabricBuildID` installed in
    /// the bundle on disk makes the running agent exit 0 at once, and launchd's `KeepAlive` starts an agent of the disk
    /// build within 20 s (its 10 s throttle included, F-PN28), which owns the account again. Weaker oracle: whether the
    /// old agent posted a notice is not observable from the test process, which cannot list the bundle's notifications.
    @Test func agentNoticesAnUpdateOnDisk() async throws {
        // Arrange
        let bound = Duration.seconds(20)

        // Act
        let observed = try await BundledAgentScenario.with(keepAlive: true) { context in
            let oldPid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            let update = try context.bundle.installUpdateInPlace()
            let start = ContinuousClock.now
            let newPid = try await context.root.waitForPhase(.running, build: update, timeout: .seconds(60))
            let elapsed = start.duration(to: ContinuousClock.now)
            try await context.waitUntilOwning()
            return UpdateRun(oldPid: oldPid, newPid: newPid, elapsed: elapsed, oldAlive: kill(oldPid, 0) == 0, lastExit: try LaunchdJobs.lastExitCode(context.job))
        }

        // Assert
        #expect(observed.newPid != observed.oldPid)
        #expect(!observed.oldAlive)
        #expect(observed.elapsed < bound)
        #expect(observed.lastExit == 0)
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
                own: RegistrationStamp(build: newer.build, path: BundlePath(newer.app)), time: TimeSource(continuous: ContinuousClock(), suspending: SuspendingClock(), activity: .untracked))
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

    /// DC `agentRunsDataJobWithinFootprint` (DC 2.6, 5.5; R3-PERFORMANCE-09): the bundled agent, started with
    /// `FABRIC_DATA_JOB=footprint` so its accounts register the suite fixture migration (this build releases none),
    /// owns a store holding a 10,000-event catch-up whose fixture job was started as a schema step starts one; it runs
    /// the `anyOwner` job in bounded chunks to the end while it owns the account, and its footprint, sampled every
    /// half second while the job runs, stays under the agent's 40 MB budget. Weaker oracle: the job is a fixture that
    /// reads each chunk's events and writes only its cursor, the shape of a released transform's reads.
    @Test func agentRunsDataJobWithinFootprint() async throws {
        // Arrange
        let megabyte: Int64 = 1_024 * 1_024

        // Act
        let observed = try await BundledAgentScenario.with(environment: ["FABRIC_DATA_JOB": "footprint"]) { context in
            let creator = try await context.scenario.instance.registerUser(prefix: "datajob")
            let rooms = try await CatchUpRooms.create(10, scenario: context.scenario, creator: creator, user: context.account.user)
            try await CatchUpRooms.send(1_000, to: rooms, scenario: context.scenario, creator: creator)
            try await context.waitUntilCaughtUp()
            context.job.stop()
            let store = StoreLocation(root: FabricPaths(root: context.root.root), account: context.account.key).paths.store.path(percentEncoded: false)
            _ = try ToolRun.require(
                "/usr/bin/sqlite3",
                [store, "INSERT INTO migration_job (job_id, cursor, processed, total) SELECT 'suite.footprint', x'', 0, count(*) FROM event"])
            let total = try DataJobProbe.total(store)
            try context.job.start()
            let pid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            var peak = try AgentFootprint.measure(pid).bytes
            let end = ContinuousClock.now + .seconds(600)
            while try DataJobProbe.isRunning(store), ContinuousClock.now < end {
                peak = max(peak, try AgentFootprint.measure(pid).bytes)
                try await Task.sleep(for: .milliseconds(500))
            }
            return DataJobRun(total: total, finished: try !DataJobProbe.isRunning(store), peak: peak)
        }

        // Assert
        #expect(observed.total >= 10_000)
        #expect(observed.finished)
        #expect(observed.peak < 40 * megabyte)
    }
}

/// Reads the fixture job's `migration_job` row of an account store with `sqlite3`, read-only.
enum DataJobProbe {
    /// The job's estimate.
    static func total(_ store: String) throws -> Int64 {
        let outcome = try ToolRun.require("/usr/bin/sqlite3", ["-readonly", store, "SELECT total FROM migration_job WHERE job_id = 'suite.footprint'"])
        guard let total = Int64(outcome.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw AgentRigError.tool("the fixture job has no row: \(outcome.standardOutput)")
        }
        return total
    }

    /// Whether the job still has its row (the chunk that finishes it deletes it).
    static func isRunning(_ store: String) throws -> Bool {
        let outcome = try ToolRun.require("/usr/bin/sqlite3", ["-readonly", store, "SELECT count(*) FROM migration_job WHERE job_id = 'suite.footprint'"])
        return outcome.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines) != "0"
    }
}

/// What `agentRunsDataJobWithinFootprint` observed.
struct DataJobRun: Sendable {
    /// The job's estimate: the stored events.
    let total: Int64
    /// Whether the job's row was gone when sampling ended.
    let finished: Bool
    /// The largest footprint sample.
    let peak: Int64
}

/// What PN-P7 measured.
struct FootprintRun: Sendable {
    /// Idle, owning the account.
    let idle: AgentFootprint
    /// After the 10,000-event catch-up.
    let afterCatchUp: AgentFootprint
    /// The agent's activation policy.
    let policy: NSApplication.ActivationPolicy?
    /// Windows the agent owns.
    let windows: Int
}

/// What BB-A28 observed.
struct OwnershipRun: Sendable {
    /// The largest footprint sample.
    let peak: Int64
    /// App-only objects on the agent's heap.
    let appOnlyObjects: [String]
    /// App-only thread names.
    let appOnlyThreads: [String]
    /// The malformed role arguments' outcomes.
    let refusals: [RoleRefusal]
}

/// What PN-S36 observed.
struct UpdateRun: Sendable {
    /// The agent before the update.
    let oldPid: Int32
    /// The agent of the disk build.
    let newPid: Int32
    /// From the update to the new agent's `running`.
    let elapsed: Duration
    /// Whether the old agent still lived.
    let oldAlive: Bool
    /// launchd's last exit code of the job.
    let lastExit: Int32?
}

/// What PN-S35 observed.
struct ReplacementRun: Sendable {
    /// The registrar's state.
    let state: RegistrationState
    /// The registration calls.
    let calls: [String]
    /// Whether the old agent still lived after the replacement.
    let oldAlive: Bool
    /// The status row once the new agent owns.
    let ownerBuild: AgentStatusRead
}
