package import FabricCore
internal import FabricNotify
internal import os

/// Standing, the accounts an episode owns and how it posts (agent access 2.3, 2.4, CR-W12-59), decided in one place for
/// both processes that serve: the agent role's `AgentLifecycle` and the agent host (`FabricHost --host-role agent`) run
/// this; only their standing source differs (the launchd registration stamp in the agent, none in the host).
///
/// Each input re-reads the standing (`reread`: the preferences, the account set or the stamp may have changed) or
/// replaces the demanded set (`demand`, from agent access's `AccessDemand` or the host's `setAccessDemand` line), and
/// the plan is computed from `AgentStanding`'s table and demand:
///
/// | Standing | Demand | Plan |
/// |----------|--------|------|
/// | `wanted` | any | `own(.everyOwnable, .standard)` |
/// | `serving(.onDemand)` | some account demanded or lingering | `own(.only(those), .silent)` |
/// | `serving(.onDemand)` | none | `idle(.noDemand)` |
/// | `serving(.noAccounts)` | any | `idle(.noAccounts)` |
/// | `dormant(.notTheRegisteredCopy)` | any | `idle(.notTheRegisteredCopy)` |
/// | `dormant(.userTurnedOff)`, `dormant(.noAccounts)` | any | `stop(reason)` |
/// | unreadable | any | unchanged |
///
/// An account stays owned for `linger` (120 s) after its demand ends, so a model's next call finds it still synced;
/// `releaseDeadline` names the next moment a lingering account leaves, and the caller feeds `lingerElapsed` then, read
/// on the injected clock (never a wall-clock wait in tests). A plan is reported only when it changed.
///
/// ```swift
/// let standing = ServingStanding(source: reader, clock: time.continuous)
/// if case .changed(let plan) = await standing.apply(.reread) { await move(to: plan) }
/// ```
package actor ServingStanding {
    /// How long an account stays owned after its demand ends (agent access 2.4).
    package static let linger: Duration = .seconds(120)

    /// The preferences, the account set and the stamp.
    private let source: any AgentStandingSource
    /// The clock the linger is measured on.
    private let clock: OpenedClock
    /// The standing last read.
    private var standing = StandingKnowledge.notRead
    /// The accounts agent work demands now.
    private var demanded: Set<AccountKey> = []
    /// Accounts whose demand ended, with the moment each stops being owned.
    private var lingering: [AccountKey: ClockReading] = [:]
    /// The plan last reported.
    private var reported = ReportedPlan.none

    /// A standing over `source`, measuring the linger on `clock`.
    package init(source: any AgentStandingSource, clock: any Clock<Duration>) {
        self.source = source
        self.clock = OpenedClock(clock, activity: Activity.current)
    }

    /// A standing over `source`, measuring the linger on `time`'s continuous clock and parking its sleeps in `time`'s
    /// activity, so a caller's tracked linger timer reaches its wait (the agent lifecycle's).
    package init(source: any AgentStandingSource, time: TimeSource) {
        self.source = source
        clock = OpenedClock(time.continuous, activity: time.activity)
    }

    /// Handles one input and reports the plan when it changed.
    package func apply(_ input: StandingInput) async -> PlanUpdate {
        switch input {
        case .reread:
            switch await source.read() {
            case .read(let outcome): standing = .read(outcome)
            case .unreadable:
                Log.launch.error("the standing could not be read; nothing changes")
                return .unchanged
            }
        case .demand(let accounts):
            let now = clock.now
            for ended in demanded.subtracting(accounts) {
                lingering[ended] = now.advanced(by: Self.linger)
            }
            for account in accounts {
                lingering[account] = nil
            }
            demanded = accounts
        case .lingerElapsed:
            break
        }
        let now = clock.now
        lingering = lingering.filter { $0.value > now }
        guard case .read(let outcome) = standing else {
            return .unchanged
        }
        let plan = Self.plan(for: outcome, owning: demanded.union(lingering.keys))
        if case .plan(let previous) = reported, previous == plan {
            return .unchanged
        }
        reported = .plan(plan)
        return .changed(plan)
    }

    /// The plan reported last, for the agent host's `servingPlan` probe (agent access 17.3).
    package var lastReported: ReportedPlan {
        reported
    }

    /// When the next lingering account stops being owned, for the caller's timer.
    package var releaseDeadline: ReleaseDeadline {
        guard let first = lingering.values.min() else {
            return .none
        }
        return .at(first)
    }

    /// Sleeps on the standing's clock until `deadline` (a `releaseDeadline` reading); throws when the task is cancelled.
    package nonisolated func sleep(until deadline: ClockReading) async throws(CancellationError) {
        try await clock.sleep(until: deadline)
    }

    /// Waits on the standing's clock until `deadline` or until `signal` moves past `generation`.
    package nonisolated func wait(until deadline: ClockReading, or signal: WakeSignal, since generation: Int) async -> TimedWake {
        await clock.wait(until: deadline, or: signal, since: generation)
    }

    /// The plan of `outcome` for an on-demand episode owning `owned` (the table above).
    package static func plan(for outcome: WantedOutcome, owning owned: Set<AccountKey>) -> ServingPlan {
        switch outcome {
        case .wanted:
            return .own(.everyOwnable)
        case .serving(.noAccounts):
            return .idle(.noAccounts)
        case .serving(.onDemand):
            return owned.isEmpty ? .idle(.noDemand) : .own(OwnershipPlan(scope: .only(owned), posting: .silent))
        case .dormant(.notTheRegisteredCopy):
            return .idle(.notTheRegisteredCopy)
        case .dormant(let reason):
            return .stop(reason)
        }
    }
}

/// The source of the agent's standing (PN 1.2.4, agent access 2.3): `AgentStandingReader` in the agent, the host's
/// stampless reader in `FabricHost`, a script in tests.
package protocol AgentStandingSource: Sendable {
    /// The standing now.
    func read() async -> StandingRead
}

/// The production reader is the agent's source.
extension AgentStandingReader: AgentStandingSource {}

/// What `ServingStanding` is told.
package enum StandingInput: Sendable, Equatable {
    /// `accountsChanged` or `agentStatusChanged`: re-read the preferences, the account set and the stamp.
    case reread
    /// The accounts agent work demands now (agent access 2.4).
    case demand(Set<AccountKey>)
    /// A lingering account's time may be up (the clock reached `releaseDeadline`).
    case lingerElapsed
}

/// What the process should be doing now (agent access 2.3).
package enum ServingPlan: Sendable, Hashable {
    /// Unregister and exit (agent) or quit (host): both preferences say not wanted.
    case stop(AgentDormancy)
    /// Idle without owning anything; the listener stays up when agent access is on.
    case idle(StandingReason)
    /// Run an episode applying this plan. It owns each account while no app holds `app.lock` and, like every agent
    /// episode while the app runs, otherwise only reads and vends request senders.
    case own(OwnershipPlan)
}

/// Why a process idles (agent access 2.3).
package enum StandingReason: Sendable, Hashable {
    /// Another copy of the app is registered: idle and never touch the job.
    case notTheRegisteredCopy
    /// Agent access serves with no ownable account (`serving(.noAccounts)`).
    case noAccounts
    /// Agent access serves on demand and nothing demands an account now (`serving(.onDemand)`).
    case noDemand
}

/// Whether an input changed the plan.
package enum PlanUpdate: Sendable, Equatable {
    /// The plan is the one reported last (or the standing could not be read).
    case unchanged
    /// The new plan.
    case changed(ServingPlan)
}

/// When the next lingering account stops being owned.
package enum ReleaseDeadline: Sendable, Equatable {
    /// No account lingers.
    case none
    /// At this reading of the standing's clock.
    case at(ClockReading)
}

/// The standing as last read.
private enum StandingKnowledge: Sendable {
    /// Not read yet: no plan before the first read.
    case notRead
    /// Read.
    case read(WantedOutcome)
}

/// The plan last reported (the agent host's `servingPlan` probe reads it, agent access 17.3).
package enum ReportedPlan: Sendable, Hashable {
    /// None yet.
    case none
    /// This one.
    case plan(ServingPlan)
}
