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
/// These two read the agent's heap and threads with `heap` and `sample`, which attach to the running agent (and need a
/// bundle signed `--debuggable`): no check run while the owner works at the Mac may attach to a process, so they run only
/// in `scripts/test.sh gui --opt-in` started by him outside the machine queue (docs/ACCEPTANCE.md, "Checks that need the
/// owner"; scripts/expected-skips.txt). Every other check of the bundled agent runs in the system step
/// (`BundledAgentTests`). The bundled agent runs on the system clocks, so the waits are `BundledAgentScenario`'s, on the
/// process launchd started.
@Suite(.scratchDirectory, .serialized, .enabled(if: GuiSuite.isOptedIn), .skippedUnderTheScreenRequest)
struct AgentBundleGuiTests {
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
            try await context.stopAgentAwaitingExit()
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
    /// media or Core Animation render name; its refusal of malformed role arguments is
    /// `BundledAgentTests/bundledExecutableRefusesMalformedRoleArguments`. The bundle is signed `--debuggable` (CR-W12-88): `heap` reads only
    /// the readonly memory of a hardened process without `get-task-allow`, and `AppOnlyState` fails a report that read
    /// nothing of the agent, so an empty answer means the agent holds no such object. The agent's footprint under the same
    /// traffic is `AgentBundleGuiReportTests/agentFootprintUnderTrafficReport`'s.
    @Test func agentRoleOfTheSharedBinaryCreatesNoAppOnlyState() async throws {
        // Arrange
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
            return OwnershipRun(
                stored: try context.encryptedEventCount() - before, appOnlyObjects: try AppOnlyState.heapObjects(of: pid),
                appOnlyThreads: try AppOnlyState.threadNames(of: pid))
        }

        // Assert
        #expect(observed.stored == messages)
        #expect(observed.appOnlyObjects.isEmpty)
        #expect(observed.appOnlyThreads.isEmpty)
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
        try await context.stopAgentAwaitingExit()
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
