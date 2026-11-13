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
/// PN-S36, DC `agentRunsDataJobInChunksToItsEnd`): the shared executable's headless role owns no window and runs with policy
/// `.prohibited`, holds no app-only state idle, after a catch-up and under traffic, refuses malformed role arguments, is
/// replaced before a newer copy migrates, restarts on an update installed in place and runs a data job in chunks to its
/// end. Every check is an exact fact (the class and thread censuses of `AppOnlyState` among them); the figures of the same
/// rows (footprint, dirty memory, restart time) are `AgentBundleGuiReportTests`' (docs/TESTING.md rules 3 and 4; BB
/// CR-W13-94, CR-W13-136).
///
/// The `gui` suite runs them (`scripts/test.sh gui --opt-in`, the owner at the Mac); everywhere else they are skipped. The
/// bundled agent runs on the system clocks, so the waits are `BundledAgentScenario`'s, on the process launchd started.
@Suite(.scratchDirectory, .serialized, .enabled(if: GuiSuite.isOptedIn), .skippedUnderTheScreenRequest)
struct AgentBundleGuiTests {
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

    /// PN-P7's censuses, with ES-S6's additions: idle, and again after a 10,000-event catch-up, the headless role's heap
    /// holds no WebRTC, AVFoundation, AVKit, QuickLookUI, SwiftUI hosting, window or view object and no thread carries a
    /// WebRTC, media or Core Animation render name (BB-A28's class and thread censuses, BB CR-W13-94). The bundle is
    /// signed `--debuggable` so `heap` reads the agent's writable memory (CR-W12-88). Its footprint and the dirty memory
    /// of the frameworks it maps but never uses are `AgentBundleGuiReportTests/headlessRoleFootprintReport`'s figures.
    @Test func headlessRoleHoldsNoAppOnlyStateIdleAndAfterACatchUp() async throws {
        // Arrange
        let rooms = 10
        let perRoom = 1_000

        // Act
        let observed = try await BundledAgentScenario.with(signing: .debuggable) { context in
            try await context.waitUntilCaughtUp()
            let idlePid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            let idle = AppOnlyCensus(objects: try AppOnlyState.heapObjects(of: idlePid), threads: try AppOnlyState.threadNames(of: idlePid))
            context.job.stop()
            let creator = try await context.scenario.instance.registerUser(prefix: "catchup")
            let catchUp = try await CatchUpRooms.create(rooms, scenario: context.scenario, creator: creator, user: context.account.user)
            try await CatchUpRooms.send(perRoom, to: catchUp, scenario: context.scenario, creator: creator)
            try context.job.start()
            let caughtUpPid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            try await context.waitUntilOwning()
            try await context.waitUntilCaughtUp()
            let afterCatchUp = AppOnlyCensus(
                objects: try AppOnlyState.heapObjects(of: caughtUpPid), threads: try AppOnlyState.threadNames(of: caughtUpPid))
            return HeadlessCensuses(idle: idle, afterCatchUp: afterCatchUp)
        }

        // Assert
        #expect(observed.idle == AppOnlyCensus(objects: [], threads: []))
        #expect(observed.afterCatchUp == AppOnlyCensus(objects: [], threads: []))
    }

    /// BB-A28 `agentRoleOfTheSharedBinaryCreatesNoAppOnlyState`, bundle variant: owning the account while a nio peer sends
    /// 60 messages into an encrypted room, each awaited in the agent's store (no fixed duration), the agent's heap holds
    /// no WebRTC, AVFoundation, AVKit, QuickLookUI, SwiftUI hosting, window or view object and no thread carries a WebRTC,
    /// media or Core Animation render name; the bundle's executable started with a malformed role argument exits with
    /// `EX_USAGE`, logs one fault and shows no window. The bundle is signed `--debuggable` (CR-W12-88): `heap` reads only
    /// the readonly memory of a hardened process without `get-task-allow`, and `AppOnlyState` fails a report that read
    /// nothing of the agent, so an empty answer means the agent holds no such object. The agent's footprint under the same
    /// traffic is `AgentBundleGuiReportTests/agentFootprintUnderTrafficReport`'s.
    @Test func agentRoleOfTheSharedBinaryCreatesNoAppOnlyState() async throws {
        // Arrange
        let malformed = ["--role agent", "--fabric-role agent", "--fabric-role=Agent"]
        let messages = 60

        // Act
        let observed = try await BundledAgentScenario.with(signing: .debuggable) { context in
            let peer = try await context.scenario.peer("traffic")
            let room = try await context.scenario.sharedRoom(context.account, with: peer, encryption: .encrypted)
            let pid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            let before = try context.encryptedEventCount()
            for index in 1...messages {
                _ = try await peer.sendText("traffic \(index)", to: room)
                try await context.waitUntilStored(encryptedEvents: before + index)
            }
            let refusals = try malformed.map { try RoleRefusal.run(context.bundle.app, argument: $0) }
            return OwnershipRun(
                stored: try context.encryptedEventCount() - before, appOnlyObjects: try AppOnlyState.heapObjects(of: pid),
                appOnlyThreads: try AppOnlyState.threadNames(of: pid), refusals: refusals)
        }

        // Assert
        #expect(observed.stored == messages)
        #expect(observed.appOnlyObjects.isEmpty)
        #expect(observed.appOnlyThreads.isEmpty)
        #expect(observed.refusals.map(\.status) == [EX_USAGE, EX_USAGE, EX_USAGE])
        #expect(observed.refusals.map(\.faults) == [1, 1, 1])
        #expect(observed.refusals.map(\.windows) == [0, 0, 0])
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
    /// store holding a 10,000-event catch-up whose fixture job was started as a schema step starts one, and runs the
    /// `anyOwner` job in bounded chunks to its end while it owns the account. Weaker oracle: the job is a fixture that
    /// reads each chunk's events and writes only its cursor, the shape of a released transform's reads.
    @Test func agentRunsDataJobInChunksToItsEnd() async throws {
        // Arrange
        let events: Int64 = 10_000

        // Act
        let observed = try await BundledAgentScenario.with(environment: ["FABRIC_DATA_JOB": "footprint"]) { context in
            let start = try await DataJobProbe.prepare(context)
            try await context.waitUntilDataJobEnds()
            return DataJobRun(total: start.total, finished: try !DataJobProbe.isRunning(start.store))
        }

        // Assert
        #expect(observed.total >= events)
        #expect(observed.finished)
    }
}

/// The fixture job of an account store: started with `sqlite3` as a schema step starts one, and its `migration_job` row
/// read back read-only.
enum DataJobProbe {
    /// Fills the account's store with a 10,000-event catch-up (10 rooms of 1,000 messages), stops the agent, starts the
    /// fixture job over the stored events and starts the agent again; returns the store and the job's estimate, read
    /// before the agent could finish the job.
    static func prepare(_ context: BundledAgentScenario) async throws -> DataJobStart {
        let creator = try await context.scenario.instance.registerUser(prefix: "datajob")
        let rooms = try await CatchUpRooms.create(10, scenario: context.scenario, creator: creator, user: context.account.user)
        try await CatchUpRooms.send(1_000, to: rooms, scenario: context.scenario, creator: creator)
        try await context.waitUntilCaughtUp()
        context.job.stop()
        _ = try ToolRun.require(
            "/usr/bin/sqlite3",
            [context.storePath, "INSERT INTO migration_job (job_id, cursor, processed, total) SELECT 'suite.footprint', x'', 0, count(*) FROM event"])
        let total = try total(context.storePath)
        try context.job.start()
        return DataJobStart(store: context.storePath, total: total)
    }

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

/// A fixture job just started: the account store's path and the job's estimate.
struct DataJobStart: Sendable {
    /// The account store.
    let store: String
    /// The job's estimate: the stored events.
    let total: Int64
}

/// What `agentRunsDataJobInChunksToItsEnd` observed.
struct DataJobRun: Sendable {
    /// The job's estimate: the stored events.
    let total: Int64
    /// Whether the job's row was gone once the wait for its end returned.
    let finished: Bool
}

/// What `headlessRoleOwnsNoWindowAndRunsProhibited` observed.
struct HeadlessFacts: Sendable {
    /// Whether LaunchServices knows the agent as an application (`NSRunningApplication` resolves its pid).
    let application: Bool
    /// Windows the agent owns.
    let windows: Int
    /// What the production probe makes of the agent's pid.
    let probed: ProbedProcess
}

/// The app-only state found in an agent: heap objects and threads of UI, media and WebRTC (BB-A28's censuses).
struct AppOnlyCensus: Sendable, Equatable {
    /// App-only objects on the agent's heap, by class name.
    let objects: [String]
    /// App-only thread lines.
    let threads: [String]
}

/// What PN-P7's census test observed.
struct HeadlessCensuses: Sendable {
    /// The censuses idle, owning the account.
    let idle: AppOnlyCensus
    /// The censuses after the 10,000-event catch-up.
    let afterCatchUp: AppOnlyCensus
}

/// What BB-A28 observed.
struct OwnershipRun: Sendable {
    /// The messages the agent stored.
    let stored: Int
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
