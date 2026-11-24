internal import FabricCore
internal import FabricStore

/// The membership a change leads to, whose member event shows it, and which memberships read afterwards show that the
/// change took effect (DC 12.1).
///
/// A membership read later is not always the change's own: the target may already have moved on (an invited user who
/// joined, a removed user who was banned), and the store may never have shown the change itself (a server that lazy-loads
/// the member events of users who sent nothing, D6). Reading anything but the change's own membership as "absent" sends
/// the change again, which the server then refuses (a joined user cannot be invited), and the failed head holds the room's
/// lane (C54). So a membership counts as the change holding when:
///
/// - it is the change's own membership;
/// - it satisfies what the change asks for whatever happened before (a removal or an own leave whose user is now banned:
///   the user is out, and repeating the leave could only lift the ban); or
/// - the server accepted the change and the membership is not one the change can start from, so it can only have come
///   after the change (an accepted invite read back as `join` or `ban`, an accepted unban read back as `invite`, `join` or
///   `knock`, an accepted knock read back as `invite`, `join` or `ban`, an accepted join or leave read back as `ban`).
///
/// A membership the change can start from stays ambiguous (the change may never have landed), so it is not counted:
/// an invite read back as `leave`, an unban as `ban`, a ban as anything but `ban`. After a refusal nothing narrows where
/// the change started, so only the first two rules apply (backbone 4.5's "already in that membership").
struct MembershipExpectation {
    /// Whose member event.
    let user: UserId
    /// The membership it states.
    let membership: ExpectedMembership
    /// The memberships the target can hold when the server accepts the change as this change (the auth rules of
    /// `m.room.member`, read for what the action means: an unban starts from `ban`).
    private let origins: Set<ExpectedMembership>
    /// The memberships other than `membership` that satisfy the change whatever happened before.
    private let satisfying: Set<ExpectedMembership>

    /// The expectation of `action` by `own`; forget has none.
    init?(_ action: MembershipAction, own: UserId) {
        switch action {
        case .join:
            (user, membership, origins, satisfying) = (own, .join, [.join, .leave, .invite, .knock], [])
        case .leave:
            (user, membership, origins, satisfying) = (own, .leave, [.join, .invite, .knock], [.ban])
        case .knock:
            (user, membership, origins, satisfying) = (own, .knock, [.leave, .knock], [])
        case .invite(let target):
            (user, membership, origins, satisfying) = (target, .invite, [.leave, .invite, .knock], [])
        case .kick(let target):
            (user, membership, origins, satisfying) = (target, .leave, [.join, .invite, .knock, .ban], [.ban])
        case .unban(let target):
            (user, membership, origins, satisfying) = (target, .leave, [.ban], [])
        case .ban(let target):
            (user, membership, origins, satisfying) = (target, .ban, Set(ExpectedMembership.allCases), [])
        case .forget:
            return nil
        }
    }

    /// Whether `read`, the target's membership read after the server answered the change with `answer`, shows the change
    /// holding.
    func isHeld(by read: ExpectedMembership, after answer: MembershipServerAnswer) -> Bool {
        if read == membership || satisfying.contains(read) {
            return true
        }
        switch answer {
        case .accepted: return !origins.contains(read)
        case .refused: return false
        }
    }
}

/// How the server answered a membership change, which decides what a later read can prove about it.
enum MembershipServerAnswer: Sendable, Equatable {
    /// The server applied the change: the target held one of the change's starting memberships then.
    case accepted
    /// The server refused it: the target's membership then is unknown.
    case refused
}

/// The membership a change leads to: the spec's `m.room.member` `membership` values (agent access 6.3 reports it in a
/// membership change's success).
package enum ExpectedMembership: Sendable, Hashable, CaseIterable {
    /// `join`.
    case join
    /// `leave`.
    case leave
    /// `knock`.
    case knock
    /// `invite`.
    case invite
    /// `ban`.
    case ban

    /// The `membership` value as the spec writes it.
    package var wireValue: String {
        switch self {
        case .join: "join"
        case .leave: "leave"
        case .knock: "knock"
        case .invite: "invite"
        case .ban: "ban"
        }
    }

    /// The membership a member event's `membership` names; nil for a value the spec does not define.
    package init?(wire: String) {
        switch wire {
        case "join": self = .join
        case "leave": self = .leave
        case "knock": self = .knock
        case "invite": self = .invite
        case "ban": self = .ban
        default: return nil
        }
    }

    /// The membership a `room_member.membership` code names; nil for `unknown`.
    init?(stored: Membership) {
        switch stored {
        case .join: self = .join
        case .leave: self = .leave
        case .knock: self = .knock
        case .invite: self = .invite
        case .ban: self = .ban
        case .unknown: return nil
        }
    }

    /// The membership the user's own room row names; a room read without joining has no member event, which the server
    /// answers as a leave.
    init(own: OwnMembership) {
        switch own {
        case .joined: self = .join
        case .left, .outsider: self = .leave
        case .knocked: self = .knock
        case .invited: self = .invite
        case .banned: self = .ban
        }
    }
}
