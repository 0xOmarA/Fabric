internal import FabricAccount
internal import FabricCore
internal import FabricJSON
internal import FabricNotify
internal import FabricRuntime
internal import FabricStore
internal import Synchronization

/// The agent host's standing (PN 1.2.4 as the host models it, PN-S56; agent access 2.3, 2.4, CR-W12-59): the same
/// `ServingStanding` the agent role runs, over a source without the registration stamp, re-read at start and on every
/// `agentStatusChanged` or `accountsChanged`, and told the demanded accounts by agent access's own `AccessDemand`
/// (`HostDemandSink`), as the agent's lifecycle is.
///
/// | Plan | Before the runtime runs | While it runs |
/// |---|---|---|
/// | `own(plan)` | the runtime starts under the plan | the runtime applies the plan (accounts acquired or released in place) |
/// | `idle` | the runtime starts owning nothing | the runtime owns nothing |
/// | `stop(reason)` | `dormant`: nothing is owned, synced or posted until a re-read says otherwise | the host quits, as the agent whose job the app unregisters ends (F-PN4, F-PN24) |
/// | unreadable | stays as it is | nothing changes |
///
/// A host has no bundle and no launchd job, so of `AgentStanding`'s table only the stampless rows apply, and an agent
/// host with background delivery on and no account runs so a `provision` line can sign one in. A host started while
/// both preferences say not wanted is the agent "started by hand": its self-unregistration would remove no job of its
/// own, so it idles dormant instead of ending. The `dormant` event names the reason once per dormancy. With delivery off
/// and agent access on it serves on demand, owning only what `AccessDemand` demands, silently.
///
/// ```
/// ← {"event": "dormant", "data": {"reason": "userTurnedOff", "at": 40}}
/// ```
struct HostStanding: Sendable {
    /// Standing, demand and the owned set.
    let serving: ServingStanding
    /// The other hosts' signals as they arrive.
    let platform: any ProcessSignals
    /// The accounts agent access demands.
    let demand: HostDemand
    /// Where events go.
    let output: HostOutput

    /// A standing over the host's preferences and registry, measuring the linger on `time` (the host's one clock, so a
    /// manual host's linger ends only on an advance) and parking its timer in `time`'s activity.
    init(preferences: DevicePreferences, registry: AccountRegistry, platform: any ProcessSignals, demand: HostDemand, time: TimeSource, output: HostOutput) {
        serving = ServingStanding(source: HostStandingSource(preferences: preferences, registry: registry), time: time)
        self.platform = platform
        self.demand = demand
        self.output = output
    }

    /// Waits until the standing serves (`started` with the plan the runtime starts under), or until `quit` is notified
    /// first (`quitting`). The watchers are tracked children of the caller's activity.
    func waitUntilServing(quit: WakeSignal) async -> StandingWait {
        let changes = platform.incoming()
        let wake = WakeSignal()
        let demanded = demand.generation
        return await withTrackedTaskGroup(in: Activity.current, of: Void.self) { group in
            group.addTask("host.standing.signals") {
                for await signal in changes where Self.mayChangeStanding(signal) {
                    wake.notify()
                }
            }
            group.addTask("host.standing.quit") {
                await quit.wait(since: 0)
                wake.notify()
            }
            group.addTask("host.standing.demand") {
                await demand.changes(waking: wake, since: demanded)
            }
            defer { group.cancelAll() }
            var seen = DemandSeen.none
            while true {
                let generation = wake.generation
                if quit.generation > 0 {
                    return .quitting
                }
                switch await nextPlan(seen: &seen) {
                case .changed(.own(let plan)): return .started(plan)
                case .changed(.idle): return .started(Self.idlePlan)
                case .changed(.stop(let reason)): report(reason)
                case .unchanged: break
                }
                await wake.wait(since: generation)
            }
        }
    }

    /// Follows `signals` and demand while the runtime runs, applying each plan to `runtime`; returns once a plan says
    /// stop (the caller then quits), or when the signals end.
    func followWhileRunning(_ signals: TrackedStream<ProcessSignal>, runtime: ProcessRuntime) async -> RunningStanding {
        let wake = WakeSignal()
        let ended = WakeSignal()
        let demanded = demand.generation
        return await withTrackedTaskGroup(in: Activity.current, of: Void.self) { group in
            group.addTask("host.standing.signals") {
                for await signal in signals where Self.mayChangeStanding(signal) {
                    wake.notify()
                }
                ended.notify()
                wake.notify()
            }
            group.addTask("host.standing.demand") {
                await demand.changes(waking: wake, since: demanded)
            }
            defer { group.cancelAll() }
            var seen = DemandSeen.none
            while true {
                let generation = wake.generation
                if ended.generation > 0 {
                    return .unchanged
                }
                switch await nextPlan(seen: &seen) {
                case .changed(.own(let plan)): await runtime.apply(plan)
                case .changed(.idle): await runtime.apply(Self.idlePlan)
                case .changed(.stop(let reason)):
                    report(reason)
                    return .switchedOff
                case .unchanged: break
                }
                switch await serving.releaseDeadline {
                case .none:
                    await wake.wait(since: generation)
                case .at(let deadline):
                    if case .deadline = await serving.wait(until: deadline, or: wake, since: generation),
                        case .changed(let plan) = await serving.apply(.lingerElapsed)
                    {
                        switch plan {
                        case .own(let ownership): await runtime.apply(ownership)
                        case .idle: await runtime.apply(Self.idlePlan)
                        case .stop(let reason):
                            report(reason)
                            return .switchedOff
                        }
                    }
                }
            }
        }
    }

    /// The plan after applying the demand when it changed since `seen`, then a re-read.
    private func nextPlan(seen: inout DemandSeen) async -> PlanUpdate {
        var update = PlanUpdate.unchanged
        let current = demand.current
        if case .accounts(let previous) = seen, previous == current {
            update = .unchanged
        } else {
            seen = .accounts(current)
            update = await serving.apply(.demand(current))
        }
        let reread = await serving.apply(.reread)
        if case .changed = reread {
            return reread
        }
        return update
    }

    /// What an idle host's runtime owns: nothing, posting nothing.
    private static let idlePlan = OwnershipPlan(scope: .only([]), posting: .silent)

    /// Reports the dormancy.
    private func report(_ reason: AgentDormancy) {
        let name =
            switch reason {
            case .userTurnedOff: "userTurnedOff"
            case .noAccounts: "noAccounts"
            case .notTheRegisteredCopy: "notTheRegisteredCopy"
            }
        output.event("dormant", JSONObject(members: [JSONObject.Member(key: "reason", value: .string(name))]))
    }

    /// Whether `signal` may follow a change of the preferences or the account set (PN 1.2.4's re-read triggers).
    private static func mayChangeStanding(_ signal: ProcessSignal) -> Bool {
        switch signal {
        case .agentStatusChanged, .accountsChanged: true
        case .storeCommitted, .commandsSubmitted, .yieldRequested, .ownershipReleased, .activationRequested, .sealingAccessRequested,
            .logExportRequested, .agentAccessChanged, .logExportWritten, .quitRequested:
            false
        }
    }
}

/// The host's standing source: `AgentStanding`'s stampless table, except that a host with background delivery on and no
/// account runs (`wanted`), so a `provision` line can sign one in.
struct HostStandingSource: AgentStandingSource {
    /// The preferences.
    let preferences: DevicePreferences
    /// The account rows.
    let registry: AccountRegistry

    /// The standing now.
    func read() async -> StandingRead {
        do {
            let delivery = try await preferences.backgroundDelivery()
            let access = try await preferences.agentAccess()
            let presence = AgentStanding.presence(of: try await registry.accounts())
            if delivery == .known(.on), presence == .none {
                return .read(.wanted)
            }
            return .read(AgentStanding.unstamped(delivery: delivery, access: access, accounts: presence))
        } catch {
            return .unreadable
        }
    }
}

/// The accounts agent work demands, as agent access's own `AccessDemand` publishes them (`HostDemandSink`, agent access
/// 2.4): the host's counterpart of the agent lifecycle's `demandChanged` input, which its standing loop applies to the
/// same `ServingStanding`. Nothing else fills it, so the set a host's standing serves is always the app's rule's.
final class HostDemand: Sendable {
    /// The demanded set and the wakes of its readers.
    private let state = Mutex(Set<AccountKey>())
    /// Notified at every change.
    private let changed = WakeSignal()

    /// An empty demand.
    init() {}

    /// The demanded accounts now.
    var current: Set<AccountKey> {
        state.withLock { $0 }
    }

    /// Replaces the demanded accounts.
    func set(_ accounts: Set<AccountKey>) {
        state.withLock { $0 = accounts }
        changed.notify()
    }

    /// The change count, read before the demand is: a change after the reading wakes `changes(waking:since:)`.
    var generation: Int {
        changed.generation
    }

    /// Notifies `wake` at every change after `start` (a `generation` read before the caller read `current`, so a change
    /// between that read and this task's start is not lost) until the calling task is cancelled.
    func changes(waking wake: WakeSignal, since start: Int) async {
        var generation = start
        while !Task.isCancelled {
            await changed.wait(since: generation)
            generation = changed.generation
            wake.notify()
        }
    }
}

/// The demand a standing loop applied last.
private enum DemandSeen {
    /// None yet.
    case none
    /// This set.
    case accounts(Set<AccountKey>)
}

/// How waiting for the standing ended.
enum StandingWait: Sendable, Equatable {
    /// The standing serves: the runtime starts under this plan.
    case started(OwnershipPlan)
    /// The host quits before it served.
    case quitting
}

/// How watching the running host's standing ended.
enum RunningStanding: Sendable, Equatable {
    /// A plan said stop: the host quits.
    case switchedOff
    /// The signals ended without a stop.
    case unchanged
}
