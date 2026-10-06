package import FabricCore
package import FabricVoIP

/// Decides whether an incoming call invite rings, waits or is shown otherwise (PN 1.9; pure, inside the ledger
/// transaction after the room's whole delta is applied and decrypted).
///
/// A live invite rings for min(lifetime, 120 s) − min(clamped age, 10 s) − time since receipt. The 10 s bound
/// exists because tuwunel's age includes the sending server's clock skew (backbone F21): a live invite reached
/// the homeserver within its observation window, so a larger age is skew, not delay, and a slow federated clock
/// cannot turn a ringing call into a missed one (attacks R1-IC-08, R1-B5). The 120 s cap bounds a ghost ring
/// when a hangup is lost. A live invite without an age rings for min(lifetime, 60 s) from receipt; a missing
/// age is never read as zero. Catch-up invites never ring. Under 10 s remaining nothing rings.
///
/// ```swift
/// switch RingDecider.decide(inputs) {
/// case .ring(let remaining): present(ring, until: now + remaining)
/// case .waiting(let remaining): presentCallWaiting(until: now + remaining)
/// case .noRing, .stop: break
/// }
/// ```
package enum RingDecider {
    /// The cap on a ring's duration whatever the invite's lifetime.
    package static let ringCap: Duration = .seconds(120)
    /// The most a live invite's age may shorten its ring (plausibility bound).
    package static let plausibleAge: Duration = .seconds(10)
    /// The ring duration of a live invite whose age the server did not report.
    package static let unknownAgeRing: Duration = .seconds(60)
    /// Below this remaining lifetime nothing rings.
    package static let minimumRemaining: Duration = .seconds(10)

    /// The decision for an invite seen in this transaction.
    package static func decide(_ inputs: RingInputs) -> RingDecision {
        guard case .incoming = inputs.direction else {
            return .noRing(.ownCall)
        }
        if case .anotherUser = inputs.invitee {
            return .noRing(.notForMe)
        }
        if case .public = inputs.joinRule {
            return .noRing(.publicRoom)
        }
        guard case .notifies = inputs.push else {
            return .noRing(.silentByRules)
        }
        guard case .open = inputs.settlement else {
            return .noRing(.alreadySettled)
        }
        guard case .live = inputs.arrival else {
            switch inputs.age {
            case .known: return .noRing(.catchUpArrival)
            case .confirmedAbsent, .unknown, .unavailable: return .noRing(.unknownAgeOutsideLive)
            }
        }
        let remaining = remainingRing(lifetime: inputs.lifetime, age: inputs.age, sinceReceipt: inputs.sinceReceipt)
        guard remaining >= minimumRemaining else {
            return .noRing(.expired)
        }
        switch inputs.busy {
        case .idle: return .ring(remaining: remaining)
        case .inAnotherCall: return .waiting(remaining: remaining)
        }
    }

    /// The ring time left at commit for a live invite (PN 1.9 "Start" and "Unknown age").
    package static func remainingRing(lifetime: Duration, age: Knowledge<EventAge>, sinceReceipt: Duration) -> Duration {
        let elapsed = max(sinceReceipt, .zero)
        switch age {
        case .known(let known):
            return min(lifetime, ringCap) - min(known.duration, plausibleAge) - elapsed
        case .confirmedAbsent, .unknown, .unavailable:
            return min(lifetime, unknownAgeRing) - elapsed
        }
    }

    /// How a ring of `record` ends now, if its call is settled; `nil` while the call is still open.
    ///
    /// The store cannot tell which own device answered or declined, so an own answer or rejection is
    /// "elsewhere"; the app records `answeredHere` and `declinedHere` itself. A hangup after an answer ends the
    /// ring without a missed call; a hangup before any answer, or the caller leaving, is the caller ending it.
    package static func stopOutcome(of record: CallRecord) -> RingOutcome? {
        switch record.phase {
        case .invited:
            return nil
        case .answered, .otherAnswerSelected:
            return .answeredElsewhere
        case .rejected:
            return .declinedElsewhere
        case .hungUp, .otherPartyLeft:
            switch record.answer {
            case .none: return .callerEnded
            case .answered: return .answeredElsewhere
            }
        }
    }

    /// Whether a catch-up invite is still within its lifetime (clamped age plus time since receipt under the
    /// lifetime, PN 1.9 "`catchUp` invite"): it is then shown as "Call from" with Call Back, otherwise as a
    /// missed call. An unknown age is never read as young.
    package static func catchUpStillWithinLifetime(lifetime: Duration, age: Knowledge<EventAge>, sinceReceipt: Duration) -> Bool {
        guard case .known(let known) = age else {
            return false
        }
        return known.duration + max(sinceReceipt, .zero) < lifetime
    }
}

/// Everything the decider reads about one invite.
package struct RingInputs: Sendable, Equatable {
    /// Incoming or the user's own call.
    package let direction: CallDirection
    /// Who the invite is for.
    package let invitee: InviteeScope
    /// The room's join rule.
    package let joinRule: RingJoinRule
    /// The push decision for the invite.
    package let push: RingPush
    /// Whether the store already settled the call.
    package let settlement: CallSettlement
    /// The invite candidate's arrival class.
    package let arrival: ArrivalClass
    /// The invite's clamped age at receipt.
    package let age: Knowledge<EventAge>
    /// The invite's declared lifetime.
    package let lifetime: Duration
    /// Time since the response carrying it was received (`ContinuousClock`, sleep included).
    package let sinceReceipt: Duration
    /// Whether the account is in another call.
    package let busy: RingBusy

    /// Inputs from their parts.
    package init(
        direction: CallDirection, invitee: InviteeScope, joinRule: RingJoinRule, push: RingPush, settlement: CallSettlement,
        arrival: ArrivalClass, age: Knowledge<EventAge>, lifetime: Duration, sinceReceipt: Duration, busy: RingBusy
    ) {
        self.direction = direction
        self.invitee = invitee
        self.joinRule = joinRule
        self.push = push
        self.settlement = settlement
        self.arrival = arrival
        self.age = age
        self.lifetime = lifetime
        self.sinceReceipt = sinceReceipt
        self.busy = busy
    }
}

/// Whether a room is public for ringing (an unknown join rule rings: missing a call is worse than a ring).
package enum RingJoinRule: Sendable, Equatable {
    /// `join_rule: public`.
    case `public`
    /// Any other join rule, or none known.
    case notPublic
}

/// The push decision for an invite as ringing needs it.
package enum RingPush: Sendable, Equatable {
    /// A rule notifies (normally `.m.rule.call` with sound `ring`).
    case notifies
    /// No rule notifies.
    case silent
}

/// Whether the account has an answered call in progress.
package enum RingBusy: Sendable, Equatable {
    /// No other call.
    case idle
    /// Another call is active: a silent call-waiting alert instead of a ring.
    case inAnotherCall
}
