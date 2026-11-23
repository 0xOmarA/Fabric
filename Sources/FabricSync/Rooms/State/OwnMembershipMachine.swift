package import FabricProtocol
package import FabricStore

/// The own-membership machine of DC 9.1: the user's membership in a room moves only on the user's own
/// `m.room.member` events and on definitive outcomes, never on the bare section a room appeared in when that
/// section contradicts what the store holds (rooms M3, C49).
///
/// The machine is pure. `RoomStateIngest` gathers the evidence of one delta, asks for a decision and writes
/// it; a `mismatch` changes nothing and asks for a targeted read of the own member event
/// (`GET /rooms/{roomId}/state/m.room.member/{self}`), whose answer comes back through
/// `RoomStateIngest.applyOwnMembership(_:room:in:)`. A server that forgets to send a leave therefore never
/// removes a room, and a server that drops a room from a section by mistake never makes Fabric leave it.
///
/// ```swift
/// switch OwnMembershipMachine.decide(prior: .stored(.joined), evidence: .sectionOnly(.leave)) {
/// case .mismatch(let mismatch): ...       // verify before removing the room (C49)
/// case .transition(let transition): ...
/// case .unchanged: ...
/// }
/// ```
package enum OwnMembershipMachine {
    /// The decision for one piece of evidence against the stored value.
    ///
    /// An own member event always decides. Without one, an invite or knock section decides (its stripped state
    /// is the invite), a room never seen takes the section's membership, a section that agrees with the stored
    /// value changes nothing, and a `join` or `leave` section that disagrees is a mismatch.
    package static func decide(prior: PriorMembership, evidence: OwnMembershipEvidence) -> OwnMembershipDecision {
        let target: OwnMembership
        switch (prior, evidence) {
        case (_, .memberEvent(let membership)):
            target = membership
        case (_, .sectionOnly(.invite)):
            target = .invited
        case (_, .sectionOnly(.knock)):
            target = .knocked
        case (.unseen, .sectionOnly(let section)):
            target = implied(by: section)
        case (.stored(let stored), .sectionOnly(let section)):
            guard agrees(stored, with: section) else {
                return .mismatch(OwnMembershipMismatch(stored: stored, section: section))
            }
            return .unchanged(stored)
        }
        return transition(from: prior, to: target)
    }

    /// The decision for a definitive value: an intent's recorded outcome or the verified own member event.
    package static func decide(prior: PriorMembership, definitive membership: OwnMembership) -> OwnMembershipDecision {
        transition(from: prior, to: membership)
    }

    /// The own membership a member event's `membership` names; `nil` for a value the spec does not define,
    /// which cannot decide anything.
    package static func membership(of state: MembershipState) -> OwnMembership? {
        switch state {
        case .join: .joined
        case .invite: .invited
        case .knock: .knocked
        case .leave: .left
        case .ban: .banned
        case .unknown: nil
        }
    }

    /// `unchanged` when the value stays, else the transition.
    private static func transition(from prior: PriorMembership, to target: OwnMembership) -> OwnMembershipDecision {
        if case .stored(let stored) = prior, stored == target {
            return .unchanged(stored)
        }
        return .transition(OwnMembershipTransition(from: prior, to: target))
    }

    /// The membership a section implies for a room seen for the first time.
    private static func implied(by section: MembershipGroup) -> OwnMembership {
        switch section {
        case .join: .joined
        case .invite: .invited
        case .knock: .knocked
        case .leave: .left
        }
    }

    /// Whether a `join` or `leave` section is consistent with the stored membership.
    private static func agrees(_ stored: OwnMembership, with section: MembershipGroup) -> Bool {
        switch (section, stored) {
        case (.join, .joined), (.leave, .left), (.leave, .banned), (.leave, .outsider): true
        case (.join, .invited), (.join, .knocked), (.join, .left), (.join, .banned), (.join, .outsider): false
        case (.leave, .joined), (.leave, .invited), (.leave, .knocked): false
        case (.invite, _), (.knock, _): true
        }
    }
}

/// What the store held before a decision.
package enum PriorMembership: Sendable, Hashable {
    /// The room was never seen.
    case unseen
    /// The stored own membership.
    case stored(OwnMembership)
}

/// What one delta says about the user's own membership.
package enum OwnMembershipEvidence: Sendable, Hashable {
    /// The user's own `m.room.member` event (the last one in `state_after`, or in legacy state followed by the
    /// replayed timeline) with a membership the spec defines.
    case memberEvent(OwnMembership)
    /// No usable own member event: only the section the room appeared in.
    case sectionOnly(MembershipGroup)
}

/// The machine's answer.
package enum OwnMembershipDecision: Sendable, Hashable {
    /// The stored value stays.
    case unchanged(OwnMembership)
    /// The value moves.
    case transition(OwnMembershipTransition)
    /// The section contradicts the stored value without an own member event: nothing changes until the own
    /// member event is read from the server.
    case mismatch(OwnMembershipMismatch)
}

/// A change of own membership and what it implies (DC 9.1).
package struct OwnMembershipTransition: Sendable, Hashable {
    /// The value before.
    package let from: PriorMembership
    /// The value after.
    package let to: OwnMembership

    /// A transition from its parts.
    package init(from: PriorMembership, to: OwnMembership) {
        self.from = from
        self.to = to
    }

    /// Whether both epochs move: a transition into joined, invited or knocked from any other value.
    package var startsMembershipEpoch: Bool {
        switch to {
        case .joined, .invited, .knocked: true
        case .left, .banned, .outsider: false
        }
    }

    /// Whether the transition enters `joined`, which seals the live end and resets coverage.
    package var entersJoined: Bool {
        to == .joined
    }

    /// Whether the transition leaves `joined`, which seals the live end.
    package var leavesJoined: Bool {
        from == .stored(.joined)
    }

    /// Whether an invite or knock ended, so its stripped state is no longer the room's view.
    package var endsInviteOrKnock: Bool {
        switch (from, to) {
        case (.stored(.invited), .invited), (.stored(.knocked), .knocked): false
        case (.stored(.invited), _), (.stored(.knocked), _): true
        case (.unseen, _), (.stored(.joined), _), (.stored(.left), _), (.stored(.banned), _), (.stored(.outsider), _): false
        }
    }
}

/// A section that contradicts the stored own membership (`RoomAnomaly.ownMembershipMismatch`, DC 6.9).
package struct OwnMembershipMismatch: Sendable, Hashable {
    /// What the store holds.
    package let stored: OwnMembership
    /// The section the room appeared in.
    package let section: MembershipGroup

    /// A mismatch from its parts.
    package init(stored: OwnMembership, section: MembershipGroup) {
        self.stored = stored
        self.section = section
    }
}
