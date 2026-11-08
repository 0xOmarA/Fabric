package import FabricCore
package import FabricStore
internal import os

/// The startup state machines of both roles (PN 1.13, C81): explicit phases, each with a bound, a published
/// progress event and a typed, actionable failure, so startup never hangs without progress, error or escape.
///
/// No phase needs the network, a keychain prompt or another server to advance (backbone 6.2): the app reaches its
/// first interactive frame from readers alone, and registration and ownership run beside the UI with their own
/// bounds, so an unreachable homeserver, an agent that does not yield or a registration that hangs never holds
/// the UI back. A phase that exceeds its bound ends with `phaseTimedOut`, which the UI shows with its fix.
///
/// App: `instanceLock` (500 ms; a held lock makes this instance an activator that yields to the running UI and
/// exits), `readers` (first frame), then `registration` (15 s) and `ownership` (10 s without agent liveness)
/// beside the UI. Agent: `launching` (`agent.lock`; a second instance exits 0), `status` (1 s; a fault continues
/// with defaults), `wanted` (dormant when not wanted or not the registered copy, serving when only agent access wants
/// it), `accounts` (unbounded, per account health).
///
/// ```swift
/// let machine = StartupMachine(time: time, progress: sink)
/// switch await machine.runApp(steps) {
/// case .interactive: showMainWindow()
/// case .activator: yieldActivationAndExit()
/// case .actionableError(let error): showStartupError(error)
/// }
/// ```
package struct StartupMachine: Sendable {
    /// How long the app retries `app.lock` (the agent probes it with `LOCK_SH`).
    package static let instanceLockBound: Duration = .milliseconds(500)
    /// The app's bound for its first frame from readers; with the lock's bound it keeps the whole path to an
    /// interactive frame or an actionable error under 5 s (C81).
    package static let readersBound: Duration = .seconds(3)
    /// How long registration may take before its banner (PN 1.13).
    package static let registrationBound: Duration = .seconds(15)
    /// How long ownership may wait without agent liveness before escalation (PN 1.13, 1.3.3).
    package static let ownershipBound: Duration = .seconds(10)
    /// The agent's bound for opening `agent.sqlite` and reading build IDs and authorisation.
    package static let statusBound: Duration = .seconds(1)

    /// The clock bounds are measured on.
    private let clock: OpenedClock
    /// The activity a phase and its bound race in, so a tracked caller parks while a phase waits (backbone 3.7).
    private let activity: Activity
    /// Where progress goes.
    private let progress: any StartupProgressSink

    /// A machine timing phases on `time`'s continuous clock and publishing to `progress`.
    package init(time: TimeSource, progress: any StartupProgressSink) {
        clock = OpenedClock.continuous(of: time)
        activity = time.activity
        self.progress = progress
    }

    /// The app role's startup: returns at its milestone (interactive, activator or an actionable error), leaving
    /// registration and ownership running in the background steps' own tasks.
    package func runApp(_ steps: any AppStartupSteps) async -> StartupMilestone {
        await progress.entered(.instanceLock)
        switch await bounded(.instanceLock, Self.instanceLockBound, { await steps.takeInstanceLock() }) {
        case .finished(.acquired):
            break
        case .finished(.heldByAnotherInstance):
            return await reach(.activator)
        case .finished(.failed(let failure)):
            return await reach(.actionableError(.instanceLock(failure)))
        case .timedOut:
            return await reach(.actionableError(.phaseTimedOut(.instanceLock)))
        }
        await progress.entered(.readers)
        switch await bounded(.readers, Self.readersBound, { await steps.openReaders() }) {
        case .finished(.ready):
            break
        case .finished(.failed(let error)):
            return await reach(.actionableError(error))
        case .timedOut:
            return await reach(.actionableError(.phaseTimedOut(.readers)))
        }
        await progress.entered(.registration)
        await progress.entered(.ownership)
        await steps.startBackgroundPhases(registration: Self.registrationBound, ownership: Self.ownershipBound)
        return await reach(.interactive)
    }

    /// The agent role's startup up to its accounts phase.
    package func runAgent(_ steps: any AgentStartupSteps) async -> AgentStartupMilestone {
        await progress.entered(.launching)
        switch await steps.takeAgentLock() {
        case .acquired:
            break
        case .heldByAnotherInstance:
            Log.launch.notice("another agent instance holds agent.lock; this instance exits")
            return .exitDuplicate
        case .failed(let failure):
            Log.launch.fault("agent.lock could not be taken: \(String(describing: failure), privacy: .public)")
            return .exitDuplicate
        }
        await progress.entered(.status)
        switch await bounded(.status, Self.statusBound, { await steps.writeStatus() }) {
        case .finished(.written):
            break
        case .finished(.failed(let failure)):
            Log.launch.fault("agent status not written, continuing with defaults: \(String(describing: failure), privacy: .public)")
        case .timedOut:
            Log.launch.fault("agent status not written within its bound, continuing with defaults")
        }
        await progress.entered(.wanted)
        switch await steps.readWanted() {
        case .wanted:
            break
        case .serving(let mode):
            return .serving(mode)
        case .dormant(let reason):
            return .dormant(reason)
        }
        await progress.entered(.accounts)
        return .running
    }

    /// Runs `work` against `bound`; a timeout is published and returns at the bound whether or not the work reacts
    /// to cancellation (a step blocked on a thread or on a SQLite lock): the work runs abandonable, is cancelled, and
    /// whatever it returns later is discarded.
    private func bounded<Value: Sendable>(
        _ phase: StartupPhase, _ bound: Duration, _ work: @escaping @Sendable () async -> Value
    ) async -> Bounded<Value> {
        let clock = clock
        let result = await withTrackedTaskGroup(in: activity, of: Bounded<Value>.self) { group in
            group.addTask("startup.\(phase.name)") {
                switch await AbandonableWork.run("startup.\(phase.name).work", work, disposingLate: { _ in }) {
                case .finished(let value): .finished(value)
                case .abandoned: .timedOut
                }
            }
            group.addTask("startup.\(phase.name).bound") {
                do {
                    try await clock.sleep(for: bound)
                    return .timedOut
                } catch {
                    return .timedOut
                }
            }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            return first
        }
        if case .timedOut = result {
            Log.launch.error("startup phase \(phase.name, privacy: .public) exceeded its bound")
            await progress.timedOut(phase)
        }
        return result
    }

    /// Publishes and returns the milestone.
    private func reach(_ milestone: StartupMilestone) async -> StartupMilestone {
        await progress.reached(milestone)
        return milestone
    }
}

/// The phases of both roles (PN 1.13).
package enum StartupPhase: Sendable, Equatable {
    /// App: `app.lock`.
    case instanceLock
    /// App: registry and account readers, the first frame.
    case readers
    /// App: registration reconciliation, beside the first frame.
    case registration
    /// App: per-account ownership (yield, wait, escalation), beside the UI.
    case ownership
    /// Agent: `agent.lock`.
    case launching
    /// Agent: `agent.sqlite`, build IDs, authorisation.
    case status
    /// Agent: preference, account set and registration stamp.
    case wanted
    /// Agent: registry, per-account standby, prefix sweep.
    case accounts

    /// The phase's name in logs.
    package var name: String {
        switch self {
        case .instanceLock: "instanceLock"
        case .readers: "readers"
        case .registration: "registration"
        case .ownership: "ownership"
        case .launching: "launching"
        case .status: "status"
        case .wanted: "wanted"
        case .accounts: "accounts"
        }
    }
}

/// Where the app's startup ends: always one of these, within the bounds (C81).
package enum StartupMilestone: Sendable, Equatable {
    /// The first frame is shown and the UI is usable; background phases continue.
    case interactive
    /// Another UI instance holds `app.lock`: this instance yields activation to it and exits without a window.
    case activator
    /// Startup cannot show the account UI; the error names its fix.
    case actionableError(StartupError)
}

/// Why the app's startup shows an error instead of its account UI.
package enum StartupError: Sendable, Equatable {
    /// `app.lock` could not be opened or locked.
    case instanceLock(StoreFailure)
    /// A store the first frame reads failed (corrupt, read-only, disk full).
    case storage(StorageProblem)
    /// The registry could not be read.
    case registryUnavailable(StoreFailure)
    /// A phase exceeded its bound.
    case phaseTimedOut(StartupPhase)
}

/// Where the agent's startup ends.
package enum AgentStartupMilestone: Sendable, Equatable {
    /// Another agent instance runs (or `agent.lock` failed): exit 0.
    case exitDuplicate
    /// Not wanted or not the registered copy: owning nothing, syncing and posting nothing.
    case dormant(AgentDormancy)
    /// Serving agent access without delivering notifications (agent access 2.3); the lifecycle's standing decides what
    /// it owns.
    case serving(ServingMode)
    /// Accounts are loaded and standby begins.
    case running
}

/// How a serving agent serves (agent access 2.3): the two standings in which agent access keeps the agent registered
/// although background delivery is not wanted.
package enum ServingMode: Sendable, Hashable {
    /// No ownable account exists: the listener is up and nothing is owned (`list_accounts` answers `[]`).
    case noAccounts
    /// Background delivery is off and accounts exist: an episode owns the accounts agent work demands, silently.
    case onDemand
}

/// Why the headless role stays dormant (PN 1.2.4 `DormantReason`, without `responderOnly`).
package enum AgentDormancy: Sendable, Equatable {
    /// Background delivery is off.
    case userTurnedOff
    /// No initialised account exists.
    case noAccounts
    /// The registration stamp is absent or names another bundle path; the build is never compared.
    case notTheRegisteredCopy
}

/// The app's startup work, supplied by its composition root (and by tests with injected faults).
///
/// A bounded step whose bound passes is cancelled and abandoned: the machine reaches its milestone at the bound
/// without waiting for the step, and discards what the step returns later. A step that obtains a resource after
/// its cancellation (the lock its thread finally got) releases it itself.
package protocol AppStartupSteps: Sendable {
    /// Takes `app.lock`, retrying while the agent's shared probe holds it.
    func takeInstanceLock() async -> InstanceLockOutcome
    /// Opens the registry and account readers and renders the first frame from persisted summaries.
    func openReaders() async -> ReadersOutcome
    /// Starts registration reconciliation and per-account ownership in the background, each with its bound; returns
    /// at once.
    func startBackgroundPhases(registration: Duration, ownership: Duration) async
}

/// The agent's startup work, supplied by the agent role. `writeStatus`, the one bounded step, is abandoned at its
/// bound like the app's steps.
package protocol AgentStartupSteps: Sendable {
    /// Takes `agent.lock` without waiting.
    func takeAgentLock() async -> InstanceLockOutcome
    /// Opens `agent.sqlite` and writes the status row (build IDs, pid, instance, authorisation).
    func writeStatus() async -> StatusOutcome
    /// Reads the preference, the account set and the registration stamp.
    func readWanted() async -> WantedOutcome
}

/// What taking a role lock did.
package enum InstanceLockOutcome: Sendable, Equatable {
    /// Held by this process.
    case acquired
    /// Another instance holds it.
    case heldByAnotherInstance
    /// The file could not be opened or locked.
    case failed(StoreFailure)
}

/// What opening the first frame's readers did.
package enum ReadersOutcome: Sendable, Equatable {
    /// The first frame is ready.
    case ready
    /// It cannot be shown; the error says why.
    case failed(StartupError)
}

/// What writing the agent's status did.
package enum StatusOutcome: Sendable, Equatable {
    /// Written.
    case written
    /// Not written; the agent continues with defaults.
    case failed(StoreFailure)
}

/// Whether the agent should run, and how (PN 1.2.4, agent access 2.3).
package enum WantedOutcome: Sendable, Equatable {
    /// Background delivery is wanted and this is the registered copy.
    case wanted
    /// Delivery is not wanted (or no account exists), but agent access is on: the agent stays registered and serves.
    case serving(ServingMode)
    /// Dormant for this reason.
    case dormant(AgentDormancy)
}

/// Where startup progress goes: the UI's launch screen and the logs.
package protocol StartupProgressSink: Sendable {
    /// A phase began.
    func entered(_ phase: StartupPhase) async
    /// A phase exceeded its bound.
    func timedOut(_ phase: StartupPhase) async
    /// The app reached its milestone.
    func reached(_ milestone: StartupMilestone) async
}

/// A bounded phase's result.
private enum Bounded<Value: Sendable>: Sendable {
    /// The work finished with this value.
    case finished(Value)
    /// The bound passed first.
    case timedOut
}
