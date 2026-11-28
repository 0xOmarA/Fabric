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
/// | agent access's listener | `HostAccessListener` on a loopback port, which the shipped relay (`FabricHost --mcp-relay`) reaches (agent access 3.10), in place of the Mach service: bound in `prepare` as launchd reserves the service's port, and accepting only once the composition calls `AgentAccessEndpoint.start`, as production starts `XPCAccessListener` only once agent access is composed (a client that connects before waits; a composition that never starts it serves no client) |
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
    /// The composition's starts of the listener.
    private let starts: ListenerStarts
    /// The relay's launches of a fresh UI instance.
    private let launches: RecordedLaunches
    /// The presenter's response delegate.
    private let responses: KeptResponseDelegate
    /// The role's run once started, and whether it ended.
    private let run = AgentRunState()
    /// The agent's own host of the server's timeline, once the app quit (`alone(after:)`).
    private let host = Mutex<ComposedAppHost?>(nil)

    /// The most deadlines a stop passes before it fails.
    static let stopDeadlines = 1_000

    /// The agent of `mac`, its listener bound and nothing started: launchd starts it, and its composition starts agent
    /// access's listener.
    @MainActor
    static func prepare(on mac: CapabilityMac) async throws -> CapabilityAgent {
        let listener = try HostAccessListener(port: .anyFree)
        let port = try await listener.bind()
        let starts = ListenerStarts()
        let wire = CountedEpisodeWire()
        let launches = RecordedLaunches()
        let responses = KeptResponseDelegate()
        let options = AgentLaunchOptions(time: mac.time.timeSource, root: .folder(mac.root), keychain: .testRun(mac.run), dataJob: .released)
        let system = AgentSystem(
            options: options, builds: InstalledBuild(mac.build), own: mac.bundle, appVersion: "capability",
            presenter: RecordingPresenter(center: mac.notifications, build: mac.build, label: "agent"), responses: responses,
            platformSignals: mac.signals.agent, systemEvents: NoSystemEvents(),
            episodes: AgentEpisodeSystem(keychain: mac.keychain, transport: wire, inputIdle: RecentInput(), host: FixedHost(), activity: NoActivityAssertions()),
            registration: mac.launchd ?? CapabilityLaunchd(), launcher: launches,
            access: AgentAccessEndpoint(listener: listener) {
                listener.accept()
                starts.started()
            }, exit: ReturningExit(), logs: UnreadLogs())
        let agent = CapabilityAgent(
            composition: AgentComposition(), system: system, time: mac.time, port: port, wire: wire, listener: listener, starts: starts, launches: launches,
            responses: responses)
        mac.launchd?.load(agent)
        return agent
    }

    /// The agent's parts.
    private init(
        composition: AgentComposition, system: AgentSystem, time: ManualTimeSource, port: UInt16, wire: CountedEpisodeWire, listener: HostAccessListener,
        starts: ListenerStarts, launches: RecordedLaunches, responses: KeptResponseDelegate
    ) {
        self.composition = composition
        self.system = system
        self.time = time
        self.port = port
        self.wire = wire
        self.listener = listener
        self.starts = starts
        self.launches = launches
        self.responses = responses
    }

    /// Whether the composition started agent access's listener: only then does a client's connection reach the server.
    var accessStarted: Bool {
        listener.accepting
    }

    /// The fresh UI instances the agent's activation relay launched, in order (a notification's click while the app is
    /// closed, PN 1.10).
    var launched: [ActivationLaunch] {
        launches.launched
    }

    /// The response delegate the agent installed on its presenter, which a notification's click reaches.
    var responseDelegate: NotificationResponseDelegate? {
        responses.installed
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

    /// Keeps `host`, the agent's own host of the server's timeline, which leaves the timeline when the agent stops.
    func joined(_ host: ComposedAppHost) {
        self.host.withLock { $0 = host }
    }

    /// Stops the role as AppKit's termination request does and waits for its run to end, moving the Mac's clock to each
    /// next deadline of the stop whenever it rests short of the end; fails when it rests with no deadline left.
    func stop() async throws {
        defer { listener.stop() }
        host.withLock { $0 }?.end()
        if let again = starts.repeated {
            throw CapabilityFailure.refused("the composition started agent access's listener \(again) times; production starts it once")
        }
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

/// The composition's calls of `AgentAccessEndpoint.start`, which production makes once, after agent access is composed.
final class ListenerStarts: Sendable {
    /// The calls so far.
    private let calls = Mutex(0)

    /// None yet.
    init() {}

    /// The composition started the listener.
    func started() {
        calls.withLock { $0 += 1 }
    }

    /// The number of starts when there was more than one.
    var repeated: Int? {
        let count = calls.withLock { $0 }
        return count > 1 ? count : nil
    }
}

/// UserNotifications' response delegate, held weakly as `UNUserNotificationCenter.delegate` holds it, so a test clicks a
/// notification the agent posted as the user would and reaches the delegate only while the agent itself keeps it
/// (E4, E5: the agent made its delegate inline and kept nothing, so the center lost it and a banner's click or Reply
/// macOS handed to the agent was answered with nothing done).
final class KeptResponseDelegate: AgentResponseInstalling {
    /// The installed delegate, weakly.
    private let delegate = Mutex<WeakResponseDelegate>(WeakResponseDelegate())

    /// None yet.
    init() {}

    /// Holds `delegate` weakly, as the center does.
    func install(_ delegate: NotificationResponseDelegate) async {
        self.delegate.withLock { $0 = WeakResponseDelegate(value: delegate) }
    }

    /// The installed delegate, while something keeps it.
    var installed: NotificationResponseDelegate? {
        delegate.withLock { $0.value }
    }
}

/// A weak reference to a response delegate.
struct WeakResponseDelegate: Sendable {
    /// The delegate, while something keeps it.
    weak var value: NotificationResponseDelegate?
}

/// `NSWorkspace.openApplication`: records each launch of a fresh UI instance and reports it launched.
final class RecordedLaunches: FreshInstanceLauncher {
    /// The launches asked for.
    private let launches = Mutex<[ActivationLaunch]>([])

    /// None yet.
    init() {}

    /// The launches asked for so far, in order.
    var launched: [ActivationLaunch] {
        launches.withLock { $0 }
    }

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

/// The agent's view of the unified log in a capability test, which never exports: no scenario asks it to.
private struct UnreadLogs: ProcessLogSource {
    /// Refused.
    func exportEveryProcess(since start: Date, to destination: URL) async throws(LogExportError) -> LogExportSummary {
        throw .storeUnavailable(.allProcesses)
    }

    /// Refused.
    func exportThisProcess(since start: Date, to destination: URL) async throws(LogExportError) -> LogExportSummary {
        throw .storeUnavailable(.thisProcess)
    }
}
