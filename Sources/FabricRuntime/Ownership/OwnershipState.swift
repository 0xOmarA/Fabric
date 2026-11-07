package import FabricAccount
package import FabricCore
package import FabricStore
package import FabricSync

/// One account's ownership state in one process (backbone 3.3; published, logged at notice with role, generation and
/// reason, PN 1.3.2).
package enum OwnershipState: Sendable, Equatable {
    /// Not owner; reading only. The reason says why.
    case observing(ObservingReason)
    /// Waiting for the kernel lock.
    case acquiring
    /// Owner with this generation.
    case owning(OwnershipGeneration)
    /// Finishing the in-flight work before releasing.
    case yielding(YieldReason)
}

extension OwnershipState {
    /// The state's code in `agent_account.ownership`.
    package var code: OwnershipCode {
        switch self {
        case .observing: .observing
        case .acquiring: .acquiring
        case .owning: .owning
        case .yielding: .yielding
        }
    }
}

/// Why a process is not the owner (backbone 3.3).
package enum ObservingReason: Sendable, Equatable {
    /// The other role has priority (the agent while the app runs).
    case lowerPriority
    /// Another process holds the lock and has been asked to yield.
    case waitingForYield
    /// The store cannot be owned by this build or right now.
    case blocked(OwnershipBlock)
}

/// Why an account cannot be owned now (backbone 3.3 `observing(.blocked(OwnershipFailure))`, PN 1.3.2), with the
/// runtime's own reasons beside the lease acquirer's. A block that a transient failure caused (`registryUnreadable`, or
/// `custody`, `acquisition` and `composition` over a `busy`, `io` or full-disk store) is tried again after backbone 4.6's
/// backoff as well as at the next change (CR-W13-163).
package enum OwnershipBlock: Sendable, Equatable {
    /// The process's ownership scope leaves the account out (agent access 2.4): a serving agent owns only the accounts
    /// agent work demands.
    case outOfScope
    /// The lease acquirer refused.
    case acquisition(OwnershipFailure)
    /// The registry stage is neither `active` nor `softLoggedOut` (the stage re-check under the lock).
    case stageNotOwnable
    /// The account's registry row could not be read, before the lease or under it, so nothing is known about its stage:
    /// a failed read is never taken as a stage that cannot be owned (C15, CR-W13-163).
    case registryUnreadable(RegistryFailure)
    /// The custody check did not find the store usable (key unavailable or missing, retired, or the store's binding
    /// unreadable).
    case custody
    /// The agent's crash-loop count reached its limit at this position and build (PN 1.10.2).
    case catchUpKeepsFailing
    /// The account's owner components could not be built: an inconsistent composition (a Fabric bug), an unreadable
    /// boot session, or a store failure while they were built.
    case composition
}

/// Why an owner releases (backbone 3.3).
package enum YieldReason: Sendable, Equatable {
    /// A higher-priority process asked: a flowing response is finished, a byte-less request cancelled.
    case requested
    /// The process is quitting: the segment in flight finishes, then the owner releases.
    case terminating
    /// The writer was fenced.
    case fenced
    /// Logout of this account: `/sync` work is cancelled at once and the reconciler's last pass is skipped.
    case loggingOut
    /// The registry retired the account while this process owned it (its device was revoked, EI 1.11): `/sync` work stops
    /// as for `requested` (a response that is receiving bytes is finished, so the room keys only the old device received
    /// reach its store for the salvage), the reconciler's last pass runs, and no process owns the account again, so the
    /// salvage of a new store of the user can finish (PLAN W12.5 build note d; CR-W12-30).
    case retired
    /// The registry turned the account's access from `guest` into `member` while this process owned it (EI 1.36 step 5,
    /// PN 1.3.2): `/sync` work stops as for `requested`, the reconciler's last pass runs, and the coordinator acquires
    /// again at once in the same process, building the owner for the access the row now holds. Weaker than
    /// `terminating`, `loggingOut` and `fenced`, so a quitting app does not acquire again.
    case accessChanged
    /// The process's standing changed which accounts it may own or how their owners post (agent access 2.4,
    /// `OwnershipPlan`): `/sync` work stops as for `requested` and the reconciler's last pass runs; the coordinator
    /// acquires again at once when the account is still in scope, building the owner with the new posting profile, and
    /// otherwise waits until the scope admits it. Weaker than `terminating`, `loggingOut` and `fenced`.
    case planChanged
}

extension YieldReason {
    /// The sync engine's stop for this reason.
    package var syncStop: SyncStopReason {
        switch self {
        case .requested, .retired, .accessChanged, .planChanged: .requested
        case .terminating: .terminating
        case .fenced: .fenced
        case .loggingOut: .loggingOut
        }
    }

    /// Whether the yielding owner runs the reconciler's last pass (PN 1.3.2: never for `loggingOut`, whose
    /// notifications are only removed; never for a fenced writer, which can no longer record a pass).
    package var finalPass: FinalPassRule {
        switch self {
        case .requested, .terminating, .retired, .accessChanged, .planChanged: .run
        case .loggingOut, .fenced: .skip
        }
    }
}

/// Whether the reconciler's last pass runs.
package enum FinalPassRule: Sendable, Equatable {
    /// Run it, bounded at 1 s.
    case run
    /// Skip it.
    case skip
}

/// What becomes of the lock when an owner tears down.
package enum LockDisposition: Sendable, Equatable {
    /// Release it with the writer.
    case release
    /// Keep it held and hand it to the logout journal's wipe (`acquireForWipe`, EI 1.11).
    case handOverForWipe
}

/// A request to tear an owned account's runtime down.
package struct TeardownRequest: Sendable, Equatable {
    /// Why.
    package let reason: YieldReason
    /// What becomes of the lock.
    package let lock: LockDisposition

    /// A request from its parts.
    package init(reason: YieldReason, lock: LockDisposition) {
        self.reason = reason
        self.lock = lock
    }
}
