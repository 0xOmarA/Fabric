import FabricAccount
import FabricAgentAccess
@testable import FabricAgentRole
import FabricCore
import FabricMCP
import FabricNet
import FabricNotify
import FabricPlatform
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The headless role's composition root over a test's `AgentSystem` (backbone 10.3; agent access 2.1, 2.6, 4.3): the
/// process holds one set of episode parts, so it has exactly one Keychain custodian and one homeserver clock book, which
/// every episode's runtime and agent access read; and agent access starts the system's listener exactly once, after
/// the server is composed.
@Suite(.scratchDirectory)
struct AgentProcessCompositionTests {
    /// Every read of the process's episode parts (the runtimes' factory reads them, and so does agent access's
    /// composition) answers the same custodian and clock book, and an episode is built over that custodian and that
    /// clock book, so a sealing key one episode makes available and a server time one episode measures are the ones agent
    /// access signs, verifies and stamps with.
    @Test func processHoldsOneCustodianAndOneClockBookForEveryReader() async throws {
        // Arrange
        let starts = StartCount()
        let system = try TestAgentSystem.make(named: "one-custodian", starts: starts)
        let process = try await AgentProcess.compose(system: system)

        // Act
        let first = process.episodeParts
        let second = process.episodeParts
        let episode = try AgentRuntimes.environment(of: process.episodeParts, safetyPasses: AgentEventFeed())

        // Assert
        #expect(first.custodian === second.custodian)
        #expect(first.serverClocks === second.serverClocks)
        #expect(episode.custodian === first.custodian)
        #expect(episode.serverClocks === first.serverClocks)
    }

    /// Agent access composed over the process starts the system's listener once, as production starts the XPC
    /// listener only once the server is composed (`AgentAccessComposition.service`), so no client connects to a server
    /// that is not there and a composed server is never left unreachable.
    @Test func agentAccessStartsTheListenerOnceComposed() async throws {
        // Arrange
        let starts = StartCount()
        let system = try TestAgentSystem.make(named: "listener-start", starts: starts)
        let process = try await AgentProcess.compose(system: system)
        let runtimes = try AgentRuntimes(process: process, safetyPasses: AgentEventFeed())
        let beforeComposition = starts.count

        // Act
        let service = await AgentAccessComposition.service(process: process, runtimes: runtimes, events: AgentEventFeed())

        // Assert
        #expect(beforeComposition == 0)
        #expect(service != nil)
        #expect(starts.count == 1)
    }
}

/// An `AgentSystem` of test doubles over a fresh data root: nothing reaches the login Keychain, the wire, UserNotifications,
/// launchd or the Mach service.
enum TestAgentSystem {
    /// The system of a root named `name`, whose agent-access listener start is counted in `starts`, on `clock`, with
    /// `platformSignals` as the other processes' signals and `logs` as its view of the unified log.
    static func make(
        named name: String, starts: StartCount, clock: ManualTimeSource = ManualTimeSource(), platformSignals: any ProcessSignals = SilentSignals(),
        logs: any ProcessLogSource = OSLogExporter(subsystem: "app.fabric.tests.unread")
    ) throws -> AgentSystem {
        let root = try TestScratch.newFolder(named: name)
        let time = clock.timeSource
        let options = AgentLaunchOptions(time: time, root: .folder(root), keychain: .testRun("agent-process-\(name)"), dataJob: .released)
        let build = BuildStamp(bytes: Array(repeating: 7, count: 16))
        return AgentSystem(
            options: options, builds: StillBuild(build), own: BundlePath(root.appending(path: "Fabric.app")), appVersion: "test",
            presenter: FixedPermissionPresenter(.alertsOff), responses: IgnoredResponses(), platformSignals: platformSignals,
            systemEvents: QuietSystemEvents(),
            episodes: AgentEpisodeSystem(
                keychain: OneItemKeychain(), transport: SystemEpisodeTransport(appVersion: "test"), inputIdle: IdleForAMinute(), host: StillHost(),
                activity: NoActivityAssertions()),
            registration: RecordingRegistration(), launcher: NoLaunches(), access: AgentAccessEndpoint(listener: SilentListener()) { starts.started() },
            exit: CountingExit(), logs: logs)
    }
}

/// How many times agent access's listener was started.
final class StartCount: Sendable {
    /// The starts so far.
    private let starts = Mutex(0)

    /// None yet.
    init() {}

    /// The starts so far.
    var count: Int {
        starts.withLock { $0 }
    }

    /// Counts one start.
    func started() {
        starts.withLock { $0 += 1 }
    }
}

/// A bundle whose build never changes on disk.
final class StillBuild: AgentBundleSource {
    /// The build.
    let running: BuildStamp
    /// Keeps `stream` open.
    private let continuation: TrackedStream<DiskBuildChange>.Continuation
    /// The changes, which never come.
    private let stream: TrackedStream<DiskBuildChange>

    /// The bundle of `build`.
    init(_ build: BuildStamp) {
        running = build
        let pair = TrackedStream<DiskBuildChange>.makeStream()
        stream = pair.stream
        continuation = pair.continuation
    }

    /// The same build.
    func onDisk() -> DiskBuildReading {
        .read(running)
    }

    /// No change ever comes.
    func changes() -> TrackedStream<DiskBuildChange> {
        stream
    }
}

/// Installs nothing.
struct IgnoredResponses: AgentResponseInstalling {
    /// Drops `delegate`.
    func install(_ delegate: NotificationResponseDelegate) async {}
}

/// Input happened a minute ago.
struct IdleForAMinute: InputIdleSource {
    /// A minute.
    func idleNow() -> Duration {
        .seconds(60)
    }
}

/// A fixed Mac.
struct StillHost: HostIdentitySource {
    /// A fixed host UUID.
    func hostUUID() throws(HostIdentityError) -> HostUUID {
        try HostUUID(bytes: Array(repeating: 0x42, count: 16))
    }

    /// A fixed boot session.
    func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        try BootSessionUUID(bytes: Array(repeating: 0x24, count: 16))
    }
}

/// Launches nothing.
struct NoLaunches: FreshInstanceLauncher {
    /// Reports a launch.
    func openFreshInstance(_ activation: ActivationLaunch) async -> LaunchOutcome {
        .launched
    }
}
