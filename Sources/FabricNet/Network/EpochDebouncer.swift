import FabricCore

/// The pure machine that turns network observations into epoch advances (ES 1.3.7).
///
/// A wake advances the epoch at once and folds the path updates of the next 2 s into it, so the common wake
/// pays for one epoch. A path that comes back, or a primary interface that changes while the path stays
/// satisfied, advances it only after 2 s without further changes; returning to the interface the burst
/// started from is no change, and losing the path again drops a pending restoration. The machine also keeps
/// the path itself: the connectivity gate, the stable-path hold for token refreshes and the connectivity
/// model read it.
struct EpochDebouncer: Sendable {
    /// The path as last observed.
    private(set) var path: PathPhase = .unobserved
    /// The advance waiting for its debounce, if any.
    private var pending: PendingEpoch?
    /// Path updates before this instant fold into the last wake.
    private var wakeFoldUntil: ClockReading?
    /// The next timer token.
    private var nextToken = 0

    /// How long a path change must settle before it advances the epoch, and how long a wake absorbs changes.
    static let settleTime: Duration = .seconds(2)

    /// Applies an observation at `now`.
    mutating func observe(_ observation: NetworkObservation, now: ClockReading) -> ObservationEffects {
        let before = path.condition
        let action: DebounceAction
        switch observation {
        case .wake:
            wakeFoldUntil = now.advanced(by: Self.settleTime)
            pending = nil
            action = .advanceNow(.wake)
        case .pathUnsatisfied:
            path = .unsatisfied
            pending = nil
            action = .none
        case .pathSatisfied(let interface):
            action = pathSatisfied(interface, now: now)
        }
        let after = path.condition
        return ObservationEffects(pathChange: after == before ? nil : after, action: action)
    }

    /// A debounce timer fired: the pending cause, when the timer is still the current one and due.
    mutating func fire(token: Int, now: ClockReading) -> EpochCause? {
        guard let pending, pending.token == token, now >= pending.due else {
            return nil
        }
        self.pending = nil
        return pending.cause
    }

    /// Where the pending advance stands at `now`, reported through `RequestCoordinator.networkFollowProgress`
    /// so a driver of the clock can wait for a due timer to fire.
    func debounce(now: ClockReading) -> DebounceProgress {
        switch pending {
        case .none: .idle
        case .some(let waiting): now < waiting.due ? .settling : .due
        }
    }

    /// Whether the path has been satisfied for `duration` without interruption at `now`; an unobserved path
    /// counts as stable, since nothing shows it is still associating.
    func pathStable(for duration: Duration, now: ClockReading) -> PathStability {
        switch path {
        case .unobserved: .stable
        case .unsatisfied: .unsatisfied
        case .satisfied(_, let since):
            since.advanced(by: duration) <= now ? .stable : .settling(until: since.advanced(by: duration))
        }
    }

    /// A satisfied observation.
    private mutating func pathSatisfied(_ interface: PrimaryInterface, now: ClockReading) -> DebounceAction {
        let previous = path
        let folding = wakeFoldUntil.map { now < $0 } ?? false
        switch previous {
        case .unobserved:
            path = .satisfied(interface, since: now)
            return .none
        case .unsatisfied:
            path = .satisfied(interface, since: now)
            return folding ? .none : schedule(.pathRestored, baseline: nil, now: now)
        case .satisfied(let current, let since):
            path = .satisfied(interface, since: since)
            guard interface != current else {
                return .none
            }
            if folding {
                return .none
            }
            switch pending {
            case .some(let waiting) where waiting.cause == .primaryInterfaceChanged && waiting.baseline == interface:
                pending = nil
                return .cancelSchedule
            case .some(let waiting):
                return schedule(waiting.cause, baseline: waiting.baseline, now: now)
            case .none:
                return schedule(.primaryInterfaceChanged, baseline: current, now: now)
            }
        }
    }

    /// Starts (or restarts) the debounce of `cause`.
    private mutating func schedule(_ cause: EpochCause, baseline: PrimaryInterface?, now: ClockReading) -> DebounceAction {
        nextToken += 1
        let due = now.advanced(by: Self.settleTime)
        pending = PendingEpoch(cause: cause, due: due, baseline: baseline, token: nextToken)
        return .schedule(token: nextToken, at: due)
    }
}

/// The path as the coordinator knows it.
enum PathPhase: Sendable, Equatable {
    /// Nothing observed yet (tests, or before the runtime connected the path monitor): treated as satisfied.
    case unobserved
    /// Unsatisfied.
    case unsatisfied
    /// Satisfied through `interface`, continuously since `since`.
    case satisfied(PrimaryInterface, since: ClockReading)

    /// The gate's view of the phase.
    var condition: PathCondition {
        switch self {
        case .unobserved, .satisfied: .satisfied
        case .unsatisfied: .unsatisfied
        }
    }
}

/// Whether the path is stable enough for a token refresh (ES 1.3.7 stable-path hold).
enum PathStability: Sendable, Equatable {
    /// Satisfied long enough.
    case stable
    /// Satisfied, but not for long enough yet.
    case settling(until: ClockReading)
    /// Unsatisfied.
    case unsatisfied
}

/// What one observation changed.
struct ObservationEffects: Sendable, Equatable {
    /// The new path condition, when it changed.
    let pathChange: PathCondition?
    /// What to do about the epoch.
    let action: DebounceAction
}

/// What the debouncer asks the coordinator to do.
enum DebounceAction: Sendable, Equatable {
    /// Nothing.
    case none
    /// Advance the epoch now.
    case advanceNow(EpochCause)
    /// Call `fire(token:now:)` at the instant.
    case schedule(token: Int, at: ClockReading)
    /// The pending timer is void.
    case cancelSchedule
}

/// An advance waiting for its debounce.
private struct PendingEpoch: Sendable {
    /// Why it will advance.
    let cause: EpochCause
    /// When it is due.
    let due: ClockReading
    /// The interface the burst started from, for interface changes.
    let baseline: PrimaryInterface?
    /// The timer that may fire it.
    let token: Int
}
