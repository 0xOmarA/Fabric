import FabricAgentRole
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestTime
import Synchronization

/// `agent.lock` answering one outcome.
struct FixedLock: AgentInstanceLock {
    /// The outcome.
    let outcome: InstanceLockOutcome

    /// The outcome.
    func take() async -> InstanceLockOutcome {
        outcome
    }
}

/// Records every phase and disk build the lifecycle writes, in order.
actor RecordingRecorder: AgentPhaseRecorder {
    /// The phases, by name.
    private(set) var phases: [String] = []
    /// The disk builds recorded.
    private(set) var diskBuilds: [BuildStamp] = []

    /// Records the phase.
    func record(_ phase: AgentPhase) async -> StatusOutcome {
        phases.append(phase.name)
        return .written
    }

    /// Records the build.
    func recordDiskBuild(_ build: BuildStamp) async {
        diskBuilds.append(build)
    }
}

/// Answers successive standings from a script, repeating the last one.
actor ScriptedStanding: AgentStandingSource {
    /// The answers left.
    private var script: [StandingRead]
    /// How many reads happened.
    private(set) var reads = 0

    /// A source answering `script` in order.
    init(_ script: [StandingRead]) {
        self.script = script
    }

    /// The next answer.
    func read() async -> StandingRead {
        reads += 1
        guard script.count > 1 else {
            return script.first ?? .unreadable
        }
        return script.removeFirst()
    }
}

/// Records the calls made on the agent's own job.
final class RecordingRegistration: AgentRegistration {
    /// The calls, by name.
    private let calls = Mutex<[String]>([])

    /// The calls so far.
    var recorded: [String] {
        calls.withLock { $0 }
    }

    /// Enabled.
    func status() async -> AgentRegistrationStatus {
        calls.withLock { $0.append("status") }
        return .enabled
    }

    /// Records the call.
    func register() async throws(AgentRegistrationError) {
        calls.withLock { $0.append("register") }
    }

    /// Records the call.
    func unregister() async throws(AgentRegistrationError) {
        calls.withLock { $0.append("unregister") }
    }

    /// Records the call.
    func openLoginItemsSettings() async {
        calls.withLock { $0.append("openLoginItemsSettings") }
    }
}

/// Builds runtimes that run until stopped, counting starts, runs and stops; or refuses every start.
final class CountingRuntimes: AgentRuntimeFactory {
    /// What a start does.
    enum Behaviour {
        /// Builds a runtime.
        case builds
        /// Throws.
        case refuses
    }

    /// The behaviour.
    private let behaviour: Behaviour
    /// The events, in order.
    private let log = EventLog()

    /// A factory with `behaviour`.
    init(_ behaviour: Behaviour = .builds) {
        self.behaviour = behaviour
    }

    /// The events so far.
    var events: [String] {
        log.entries
    }

    /// A runtime, or the refusal.
    func start() async throws(AgentStartFailure) -> any AgentRuntimeHandle {
        switch behaviour {
        case .refuses:
            log.append("refused")
            throw .composition("refused by the test")
        case .builds:
            log.append("started")
            return StoppableRuntime(log: log)
        }
    }
}

/// Events appended from any task, read in order.
final class EventLog: Sendable {
    /// The events.
    private let state = Mutex<[String]>([])

    /// Appends `event`.
    func append(_ event: String) {
        state.withLock { $0.append(event) }
    }

    /// The events so far.
    var entries: [String] {
        state.withLock { $0 }
    }
}

/// A runtime whose `run()` returns once `stop()` was called.
final class StoppableRuntime: AgentRuntimeHandle {
    /// The factory's log.
    private let log: EventLog
    /// Ends when stopped.
    private let stopped: AsyncStream<Void>
    /// Ends `stopped`.
    private let stopper: AsyncStream<Void>.Continuation

    /// A runtime appending to `log`.
    init(log: EventLog) {
        self.log = log
        (stopped, stopper) = AsyncStream.makeStream(of: Void.self)
    }

    /// Runs until stopped.
    func run() async {
        for await _ in stopped {}
        log.append("ran")
    }

    /// Stops the run.
    func stop() async {
        log.append("stopped")
        stopper.finish()
    }
}

/// A running build and a settable disk reading.
struct FixedBuilds: AgentBuildSource {
    /// The running build.
    let running: BuildStamp
    /// The disk's reading.
    let disk: DiskBuildReading

    /// The disk's reading.
    func onDisk() -> DiskBuildReading {
        disk
    }
}

/// Lifecycle parts over fakes.
struct LifecycleRig {
    /// The recorder.
    let recorder = RecordingRecorder()
    /// The job.
    let registration = RecordingRegistration()
    /// The runtimes.
    let runtimes: CountingRuntimes
    /// The standing.
    let standing: ScriptedStanding
    /// The parts.
    let parts: AgentLifecycleParts
    /// The manual clocks the startup bounds and the lifecycle's children run on; nothing advances them, so no bound
    /// expires.
    let time = ManualTimeSource()

    /// A rig whose standing answers `script`.
    init(
        _ script: [StandingRead], lock: InstanceLockOutcome = .acquired, runtimes: CountingRuntimes = CountingRuntimes(),
        disk: DiskBuildReading = .read(Self.running)
    ) {
        self.runtimes = runtimes
        standing = ScriptedStanding(script)
        parts = AgentLifecycleParts(
            lock: FixedLock(outcome: lock), recorder: recorder, standing: standing, registration: registration, runtimes: runtimes,
            builds: FixedBuilds(running: Self.running, disk: disk), time: time.timeSource)
    }

    /// The running build of every rig.
    static let running = BuildStamp(bytes: Array(repeating: 1, count: 16))

    /// Runs a lifecycle over the parts with `events` already queued, then returns how it ended.
    func run(_ events: [AgentEvent]) async -> AgentExit {
        let feed = TrackedStream<AgentEvent>.makeStream()
        for event in events {
            feed.continuation.yield(event)
        }
        feed.continuation.finish()
        return await AgentLifecycle(parts: parts).run(feed.stream)
    }
}
