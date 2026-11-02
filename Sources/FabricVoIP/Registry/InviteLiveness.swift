package import FabricCore

/// How long an incoming invite may still ring: the one rule the system ring (PN 1.9, `RingDecider`) and the in-app
/// ring mirror (`CallSessionRegistry`, ES 1.6.4 and 1.6.7) share, so the mirror never shows what the system ring
/// suppresses and never refuses an invite the system ring rang for.
///
/// A live invite rings for min(lifetime, 120 s) − min(age, 10 s) − time since receipt. The 10 s bound exists because
/// tuwunel's age includes the sending server's clock skew (backbone F21): a live invite reached the homeserver within
/// its observation window, so a larger age is skew, not delay (attacks R1-IC-08, R1-B5). The 120 s cap bounds a ghost
/// ring when a hangup is lost. An invite without an age rings for min(lifetime, 60 s) from receipt; a missing age is
/// never read as zero. Under 10 s remaining nothing rings (spec `voip_events.md` lines 58-59: the invite must "remain
/// valid for long enough for the user to accept the call"). The spec's recommendation to ignore invites in rooms whose
/// join rule is `public` (lines 221-223) is `InviteJoinRule.public`.
///
/// ```swift
/// let left = InviteLiveness.remaining(lifetime: .seconds(90), age: age, sinceReceipt: waited)
/// guard left >= InviteLiveness.minimumRemaining else { return }
/// ```
package enum InviteLiveness {
    /// The cap on a ring's duration whatever the invite's lifetime.
    package static let ringCap: Duration = .seconds(120)
    /// The most a live invite's age may shorten its ring (plausibility bound).
    package static let plausibleAge: Duration = .seconds(10)
    /// The ring duration of an invite whose age the server did not report.
    package static let unknownAgeRing: Duration = .seconds(60)
    /// Below this remaining lifetime nothing rings.
    package static let minimumRemaining: Duration = .seconds(10)

    /// The ring time left for an invite of `lifetime` whose age at receipt was `age`, `sinceReceipt` after receipt.
    package static func remaining(lifetime: Duration, age: Knowledge<EventAge>, sinceReceipt: Duration) -> Duration {
        let elapsed = max(sinceReceipt, .zero)
        switch age {
        case .known(let known):
            return min(lifetime, ringCap) - min(known.duration, plausibleAge) - elapsed
        case .confirmedAbsent, .unknown, .unavailable:
            return min(lifetime, unknownAgeRing) - elapsed
        }
    }
}

/// Whether a room is public for ringing (an unknown join rule rings: missing a call is worse than a ring).
package enum InviteJoinRule: Sendable, Equatable {
    /// `join_rule: public`: invites are ignored (spec "Invitees").
    case `public`
    /// Any other join rule, or none known.
    case notPublic
}
