package import FabricAccount
package import FabricAPI
package import FabricCore
package import FabricNotify
package import FabricStore

/// Delivery health of one scope (PN 1.10.1): published in-process to the banners and the quit sheet, persisted by
/// the agent in `agent.sqlite` only so the app can show it.
///
/// `catchingUp` is progress, never a problem: a slow link or a server computing a catch-up is shown as such and
/// never produces a health notice (round 2: R2-PERFORMANCE-12).
///
/// ```swift
/// switch health {
/// case .healthy, .catchingUp: banner = nil
/// case .degraded(let problem): banner = .problem(problem)
/// }
/// ```
package enum DeliveryHealth: Sendable, Equatable {
    /// Notifications flow.
    case healthy
    /// Sync is making expected progress that has not committed yet; shown as progress, never as a problem.
    case catchingUp(CatchUpProgress)
    /// They may not; the single most important problem.
    case degraded(DeliveryProblem)
}

/// Why sync has not committed yet although it is healthy (PN 1.10.1).
package enum CatchUpProgress: Sendable, Equatable {
    /// An answer's bytes have been arriving for `SyncLivenessModel.slowLinkAfter` without it completing.
    case slowLink
    /// A computed request (server-side catch-up; never a repeated long poll) is inside its first-byte deadline.
    case serverPreparing
}

/// Why notifications may not arrive (PN 1.10.1, backbone 5.5 "Delivery health"), declared in priority order:
/// when several hold, the earliest case is the one shown (`DeliveryHealth.degraded` carries one problem).
///
/// The design places this type in FabricNotify; it lives in FabricRuntime, which owns the health model (PLAN W9.1)
/// and is the lowest target that both produces and publishes it.
package enum DeliveryProblem: Sendable, Equatable {
    /// Agent scope: the login item must be approved in System Settings.
    case loginItemNeedsApproval
    /// Agent scope: registered but no live agent within the registrar's bound (PN 1.2.3 step 6).
    case agentNotRunning(RegistrationFailure)
    /// Agent scope: an update is installed and the app has not been opened since.
    case agentOutdated
    /// Fabric's one notification permission does not allow posting (both roles, PN 1.8.1).
    case notificationsNotAuthorized(PresenterAuthorization)
    /// Account scope: the session ended (soft logout, EI 1.11).
    case sessionEnded
    /// Account scope: the sealing key cannot be read now (EI 1.6, C99).
    case sealingKeyUnavailable(Unavailability)
    /// Account scope: the store cannot be written (backbone 5.2).
    case storageUnavailable(StorageProblem)
    /// Account scope: rollback, copy or key loss detected (EI 1.7, C13).
    case storeIntegrity(StoreIntegrityProblem)
    /// Account scope: no committed batch, completed poll or received byte for 10 minutes of awake time on a
    /// satisfied path, and no computed request inside its first-byte deadline (PN 1.10.2).
    case syncStalled
    /// Account scope (agent): three process deaths in a row while owning the account at one sync position
    /// before a final segment committed (PN 1.10.2).
    case catchUpKeepsFailing
    /// Account scope: five identical unparseable responses (backbone 2.7).
    case serverResponsesUnreadable
    /// Account scope: the server refused a request of the account with `M_RESOURCE_LIMIT_EXCEEDED`, with the error's
    /// contact and message, and whether the sync engine's own retry waits on the limit (DC 6.3; CR-W6-16). It clears
    /// when a later state-changing request of the account succeeds, or a later request of a kind the limit refused.
    case resourceLimited(ResourceLimit, retry: LimitRetry)
    /// Account scope: the agent should own the account but has not acquired it for 2 minutes of awake time.
    case ownershipUnavailable
    /// Account scope: pending presented rows made no progress for 5 minutes of awake time.
    case posterStalled
}

extension DeliveryProblem {
    /// The problem's rank; a lower rank is more important (the declaration order of PN 1.10.1).
    package var rank: Int {
        switch self {
        case .loginItemNeedsApproval: 0
        case .agentNotRunning: 1
        case .agentOutdated: 2
        case .notificationsNotAuthorized: 3
        case .sessionEnded: 4
        case .sealingKeyUnavailable: 5
        case .storageUnavailable: 6
        case .storeIntegrity: 7
        case .syncStalled: 8
        case .catchUpKeepsFailing: 9
        case .serverResponsesUnreadable: 10
        case .resourceLimited: 11
        case .ownershipUnavailable: 12
        case .posterStalled: 13
        }
    }

    /// Whose delivery the problem is about (PN 1.10.2 "Process" column): the agent registration, the shared
    /// permission, or one account.
    package var scope: ProblemScope {
        switch self {
        case .loginItemNeedsApproval, .agentNotRunning, .agentOutdated: .agent
        case .notificationsNotAuthorized: .permission
        case .sessionEnded, .sealingKeyUnavailable, .storageUnavailable, .storeIntegrity, .syncStalled, .catchUpKeepsFailing,
            .serverResponsesUnreadable, .resourceLimited, .ownershipUnavailable, .posterStalled:
            .account
        }
    }

    /// The stable code written to `agent_account.problem` and into health notices (`HealthProblemCode`): the case
    /// name, plus the payload's case name where one exists, so a newer build's code round-trips unchanged.
    package var code: String {
        switch self {
        case .loginItemNeedsApproval: "loginItemNeedsApproval"
        case .agentNotRunning(.registerFailed): "agentNotRunning.registerFailed"
        case .agentNotRunning(.noLiveAgent): "agentNotRunning.noLiveAgent"
        case .agentOutdated: "agentOutdated"
        case .notificationsNotAuthorized(let value): "notificationsNotAuthorized.\(value)"
        case .sessionEnded: "sessionEnded"
        case .sealingKeyUnavailable(let reason): "sealingKeyUnavailable.\(Self.code(of: reason))"
        case .storageUnavailable(let problem): "storageUnavailable.\(problem.code)"
        case .storeIntegrity(let problem): "storeIntegrity.\(problem.code)"
        case .syncStalled: "syncStalled"
        case .catchUpKeepsFailing: "catchUpKeepsFailing"
        case .serverResponsesUnreadable: "serverResponsesUnreadable"
        case .resourceLimited(_, .syncRetrying): "resourceLimited.syncRetrying"
        case .resourceLimited(_, .awaitingUser): "resourceLimited.awaitingUser"
        case .ownershipUnavailable: "ownershipUnavailable"
        case .posterStalled: "posterStalled"
        }
    }

    /// The most important of `problems` (the lowest rank), absent when there is none.
    package static func mostImportant(of problems: some Sequence<DeliveryProblem>) -> DeliveryProblem? {
        problems.min { $0.rank < $1.rank }
    }

    /// The code of an unavailability.
    private static func code(of reason: Unavailability) -> String {
        switch reason {
        case .locked: "locked"
        case .interactionRequired: "interactionRequired"
        case .denied: "denied"
        case .transient: "transient"
        case .storeFailed: "storeFailed"
        }
    }
}

/// Whether anything retries a request a resource limit refused by itself (DESIGN 3.20.5: the card cannot be dismissed
/// while the sync engine's retry waits on the limit, because that retry clears it).
package enum LimitRetry: Sendable, Hashable {
    /// The server refused `/sync`, and the sync engine retries it under the maintenance profile until it is answered.
    case syncRetrying
    /// Only other requests were refused; nothing retries them without the user.
    case awaitingUser
}

/// Whose delivery a problem concerns.
package enum ProblemScope: Sendable, Hashable {
    /// The agent's registration (shown by the app only).
    case agent
    /// The one notification permission both roles share.
    case permission
    /// One account.
    case account
}

/// Why no agent runs after registration (PN 1.2.3; declared beside `DeliveryProblem`, which carries it).
package enum RegistrationFailure: Sendable, Equatable {
    /// `register()` threw; the OS status code is kept for the log and the banner.
    case registerFailed(code: Int)
    /// launchd did not produce a live agent of this build.
    case noLiveAgent
}

/// Why an account's store cannot be written (backbone 5.2, PN 1.3.2): what `storageUnavailable` carries.
package enum StorageProblem: Sendable, Equatable {
    /// The disk is full.
    case full
    /// A transient storage failure (I/O, busy).
    case unavailable
    /// The store's schema is newer than this build: read-only, never written or deleted (backbone 3.8).
    case readOnly(SchemaVersion)
    /// The file is damaged; it is salvaged read-only and never replaced (backbone 5.4).
    case corrupt
}

extension StorageProblem {
    /// The problem's code.
    package var code: String {
        switch self {
        case .full: "full"
        case .unavailable: "unavailable"
        case .readOnly: "readOnly"
        case .corrupt: "corrupt"
        }
    }

    /// The problem a store failure stops the account with, absent for failures that are not storage health
    /// (`fenced`, a projection-order fault, a moved position, a constraint: ownership and logic, never a full or
    /// broken disk; an unreadable sealing key is `sealingKeyUnavailable`, not storage).
    package init?(_ failure: StoreFailure) {
        switch failure {
        case .diskFull: self = .full
        case .corrupt, .corruptRow, .corruptProjection: self = .corrupt
        case .schemaTooNew(let version): self = .readOnly(version)
        case .io, .busy: self = .unavailable
        case .fenced, .positionMoved, .sealingKeyUnavailable, .constraint, .projectionOrder: return nil
        }
    }
}

/// What the custody check found wrong with a store (EI 1.7; PN-B15): what `storeIntegrity` carries.
///
/// The design declares a `StoreIntegrityProblem` in FabricStore that EI produces; none exists there, so the runtime
/// maps EI's `CustodyVerdict` into this type, which carries EI's own reasons unchanged.
package enum StoreIntegrityProblem: Sendable, Equatable {
    /// The store is retired for good (copied, rolled back, revoked, key lost by choice, missing, conflicting).
    case retired(RetirementReason)
    /// The sealing key is gone or does not belong to the store; the store is kept until the user chooses.
    case keyMissing(KeyLoss)
}

extension StoreIntegrityProblem {
    /// The problem's code.
    package var code: String {
        switch self {
        case .retired(.copiedFromAnotherMac): "copiedFromAnotherMac"
        case .retired(.rolledBack): "rolledBack"
        case .retired(.deviceRevoked): "deviceRevoked"
        case .retired(.sealingKeyLost): "sealingKeyLost"
        case .retired(.storeMissing): "storeMissing"
        case .retired(.storeIdentityConflict): "storeIdentityConflict"
        case .retired(.replacedAtUpgrade): "replacedAtUpgrade"
        case .keyMissing: "keyMissing"
        }
    }
}
