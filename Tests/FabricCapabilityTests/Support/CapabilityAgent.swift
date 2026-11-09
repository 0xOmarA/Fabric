import FabricAccount
import FabricAgentRole
import FabricCore
import FabricHostKit
import FabricMCP
import FabricNet
import FabricNotify
import FabricPlatform
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestTime
import Foundation
import Synchronization

/// The agent as it ships, composed in this process for a capability test (PLAN W15.2; agent access 2.1, 2.6):
/// `AgentComposition` over `AgentSystem`, the part `AgentRole.run()` fills from the running bundle, filled here from its
/// test column and nothing else. The lifecycle, the episodes' runtimes, the stores, the request code, the activation
/// relay and agent access's server (catalog, grants, tools, events) are the shipping code; the wire is the production
/// URL loading system, whose requests reach tuwunel through the capability server's listener, the homeserver the
/// account was signed in to.
///
/// | `AgentSystem` part | Here |
/// |--------------------|------|
/// | clocks, data root, Keychain namespace | the Mac's (`CapabilityMac`), which the app shares |
/// | builds | the installed build, never changed on disk |
/// | presenter | a recording presenter on the Mac's notification centre |
/// | process signals | the Mac's `MacSignals`, agent end |
/// | episodes' Keychain, wire, idle, host | the Mac's Keychain, `systemTransport` (counted per episode), recent input, the fixed host |
/// | registration | the Mac's launchd |
/// | agent access's listener | `HostAccessListener` on a loopback port, which the shipped relay (`FabricHost --mcp-relay`) reaches (agent access 3.10), in place of the Mach service |
/// | exit | returns, so a stop cancels the role's tasks and they end |
///
/// launchd starts it when the app registers it (`CapabilityLaunchd`); a test stops it with `stop()`, which the
/// scenario does at its end.
final class CapabilityAgent: Sendable {
    /// The shipping composition root.
    let composition: AgentComposition
    /// The operating-system parts.
    let system: AgentSystem
    /// The Mac's clock.
    let time: ManualTimeSource
    /// The loopback port agent access listens on.
    let port: UInt16
    /// The wire each episode sent over, counted.
    private let wire: CountedEpisodeWire
    /// The listener.
    private let listener: HostAccessListener
    /// The role's run once started, and whether it ended.
    private let run = AgentRunState()

    /// The most deadlines a stop passes before it fails.
    static let stopDeadlines = 1_000

    /// The agent of `mac`, its listener bound and nothing started: launchd starts it.
    @MainActor
    static func prepare(on mac: CapabilityMac) async throws -> CapabilityAgent {
        let listener = try HostAccessListener(port: .anyFree)
        let port = try await listener.start()
        let wire = CountedEpisodeWire()
        let options = AgentLaunchOptions(time: mac.time.timeSource, root: .folder(mac.root), keychain: .testRun(mac.run), dataJob: .released)
        let system = AgentSystem(
            options: options, builds: InstalledBuild(mac.build), own: mac.bundle, appVersion: "capability",
            presenter: RecordingPresenter(center: mac.notifications, build: mac.build, label: "agent"), responses: KeptResponseDelegate(),
            platformSignals: mac.signals.agent, systemEvents: NoSystemEvents(),
            episodes: AgentEpisodeSystem(keychain: mac.keychain, transport: wire, inputIdle: RecentInput(), host: FixedHost(), activity: NoActivityAssertions()),
            registration: mac.launchd ?? CapabilityLaunchd(), launcher: RecordedLaunches(), access: AgentAccessEndpoint(listener: listener) {},
            exit: ReturningExit())
        let agent = CapabilityAgent(composition: AgentComposition(), system: system, time: mac.time, port: port, wire: wire, listener: listener)
        mac.launchd?.load(agent)
        return agent
    }

    /// The agent's parts.
    private init(composition: AgentComposition, system: AgentSystem, time: ManualTimeSource, port: UInt16, wire: CountedEpisodeWire, listener: HostAccessListener) {
        self.composition = composition
        self.system = system
        self.time = time
        self.port = port
        self.wire = wire
        self.listener = listener
    }

    /// Starts the role's run as a tracked task of the Mac's clock, as launchd starts the process; a second start does
    /// nothing, as launchd does not start a running job again.
    func start() {
        let composition = composition
        let system = system
        let run = run
        run.state.withLock { state in
            guard state.task == nil else {
                return
            }
            let operation: @MainActor () async -> Int32 = {
                let status = await composition.run(system)
                run.state.withLock { $0.ended = true }
                return status
            }
            state.task = time.activity.root("capability.agent", operation: operation)
        }
    }

    /// Whether the role runs.
    var isRunning: Bool {
        run.state.withLock { $0.task != nil && !$0.ended }
    }

    /// The requests the agent's episodes have on the wire.
    func exchanges() -> Int {
        wire.inFlight()
    }

    /// The tool calls the agent is answering now: every call runs beside its deadline's timer on the Mac's clock
    /// (agent access 5.3, 5.9 step 12), the tracked task `access.call.deadline`, which sleeps from the moment the call's
    /// body starts until the body answers, so a call parked in a wait counts and an answered one does not.
    var callsRunning: Int {
        time.sleepers.count { $0.label == Self.callDeadline }
    }

    /// The label of a call's deadline timer in the tracked activity.
    static let callDeadline = "access.call.deadline"

    /// Stops the role as AppKit's termination request does and waits for its run to end, moving the Mac's clock to each
    /// next deadline of the stop whenever it rests short of the end; fails when it rests with no deadline left.
    func stop() async throws {
        defer { listener.stop() }
        guard let task = run.state.withLock({ $0.task }) else {
            return
        }
        composition.stop()
        for _ in 0...Self.stopDeadlines {
            _ = await time.activity.quiescent(waitingOnlyOn: ComposedAppHost.appOutsideWaits)
            if run.state.withLock({ $0.ended }) {
                _ = await task.value
                return
            }
            guard let next = time.nextDeadline else {
                break
            }
            await time.advance(by: next.after)
        }
        throw CapabilityFailure.rested("the agent's stop", report: "\(time.report)")
    }
}

/// The role's run, shared with the run's task.
private final class AgentRunState: Sendable {
    /// The run.
    let state = Mutex(AgentRun())
}

/// The role's run.
private struct AgentRun {
    /// The run's task, once started.
    var task: Task<Int32, Never>?
    /// Whether the run returned.
    var ended = false
}

/// Each episode's wire: the production URL loading system over the episode's census, whose coordinator's exchanges on
/// the wire (`net.inFlight`) the Mac's host reads, summed over every episode the agent ran.
final class CountedEpisodeWire: EpisodeTransportMaking {
    /// The episodes' censuses, in order.
    private let censuses = Mutex<[ResourceCensus]>([])

    /// No episode yet.
    init() {}

    /// `systemTransport` over `census`, which is kept.
    func transport(census: ResourceCensus) -> any HTTPTransport {
        censuses.withLock { $0.append(census) }
        return systemTransport(appVersion: "capability", census: census)
    }

    /// The requests on the wire now, over every episode.
    func inFlight() -> Int {
        censuses.withLock { $0 }.reduce(0) { $0 + $1.counter(CensusName("net.inFlight")).current }
    }
}

/// The installed bundle's build, which nothing changes on disk during a test.
final class InstalledBuild: AgentBundleSource {
    /// The build.
    let running: BuildStamp
    /// Keeps the changes stream open.
    private let pending: TrackedStream<DiskBuildChange>.Continuation
    /// The changes stream, which never yields.
    private let stream: TrackedStream<DiskBuildChange>

    /// The bundle of `build`.
    init(_ build: BuildStamp) {
        running = build
        let pair = TrackedStream<DiskBuildChange>.makeStream()
        stream = pair.stream
        pending = pair.continuation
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

/// UserNotifications' response delegate: kept, since no test answers a notification through the agent yet.
final class KeptResponseDelegate: AgentResponseInstalling {
    /// The installed delegate.
    private let delegate = Mutex<NotificationResponseDelegate?>(nil)

    /// None yet.
    init() {}

    /// Keeps `delegate`.
    func install(_ delegate: NotificationResponseDelegate) async {
        self.delegate.withLock { $0 = delegate }
    }
}

/// `NSWorkspace.openApplication`: records each launch of a fresh UI instance and reports it launched.
final class RecordedLaunches: FreshInstanceLauncher {
    /// The launches asked for.
    private let launches = Mutex<[ActivationLaunch]>([])

    /// None yet.
    init() {}

    /// Records `activation`.
    func openFreshInstance(_ activation: ActivationLaunch) async -> LaunchOutcome {
        launches.withLock { $0.append(activation) }
        return .launched
    }
}

/// The end of the process: returns, so the role's tasks are cancelled and the run returns.
struct ReturningExit: ProcessExit {
    /// Returns.
    func exit() {}
}
