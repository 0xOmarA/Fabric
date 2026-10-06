package import FabricStore

/// What the ring decider concluded for one call in one transaction (PN 1.9; pure).
package enum RingDecision: Sendable, Equatable {
    /// Start ringing for the remaining lifetime.
    case ring(remaining: Duration)
    /// The user is in another call: show a silent call-waiting alert for the remaining lifetime.
    case waiting(remaining: Duration)
    /// Do not ring.
    case noRing(NoRingReason)
    /// Stop an existing ring.
    case stop(RingOutcome)
}

/// Why an invite does not ring.
package enum NoRingReason: Sendable, Equatable {
    /// Placed by the user (any own device).
    case ownCall
    /// `invitee` names another user.
    case notForMe
    /// The room's join rule is `public` (spec recommendation); the timeline still shows it.
    case publicRoom
    /// The push decision for the invite is silent (the user disabled `.m.rule.call` or muted the room).
    case silentByRules
    /// Answered, selected, rejected or hung up already in the store.
    case alreadySettled
    /// The remaining lifetime at commit is under 10 s.
    case expired
    /// Server age unknown and the arrival is not live.
    case unknownAgeOutsideLive
    /// A catch-up arrival with a known age: catch-up invites never ring (PN 1.9 "`catchUp` invite"); the ledger
    /// shows a "Call from" or missed-call notification instead. Not in PN 1.9's list, which has no reason for this
    /// row of its own table (change record CR-W7-1).
    case catchUpArrival
}

/// How a ring ended (persisted in `notify_ring.outcome`).
package enum RingOutcome: Int64, PersistedCode, CaseIterable, Sendable {
    /// Answered on this Mac.
    case answeredHere = 1
    /// `m.call.answer` or `select_answer` from another own device or party.
    case answeredElsewhere = 2
    /// Declined on this Mac.
    case declinedHere = 3
    /// `m.call.reject` from another own device.
    case declinedElsewhere = 4
    /// The caller hung up or cancelled.
    case callerEnded = 5
    /// The lifetime elapsed.
    case expired = 6
    /// The user left the room.
    case membershipEnded = 7

    /// Whether the end leaves a missed-call notification (PN 1.9 "Stop": only when nobody here or elsewhere
    /// took the call).
    package var leavesMissedCall: Bool {
        switch self {
        case .callerEnded, .expired: true
        case .answeredHere, .answeredElsewhere, .declinedHere, .declinedElsewhere, .membershipEnded: false
        }
    }
}
