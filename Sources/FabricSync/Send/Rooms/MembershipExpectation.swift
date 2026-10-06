internal import FabricCore
internal import FabricStore

/// The membership a change leads to, and whose.
struct MembershipExpectation {
    /// Whose member event.
    let user: UserId
    /// The membership it states.
    let membership: ExpectedMembership

    /// The expectation of `action` by `own`; forget has none.
    init?(_ action: MembershipAction, own: UserId) {
        switch action {
        case .join: (user, membership) = (own, .join)
        case .leave: (user, membership) = (own, .leave)
        case .knock: (user, membership) = (own, .knock)
        case .invite(let target): (user, membership) = (target, .invite)
        case .kick(let target), .unban(let target): (user, membership) = (target, .leave)
        case .ban(let target): (user, membership) = (target, .ban)
        case .forget: return nil
        }
    }
}

/// The membership a change leads to.
enum ExpectedMembership: Sendable, Hashable {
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

    /// The member event's `membership`.
    var wire: String {
        switch self {
        case .join: "join"
        case .leave: "leave"
        case .knock: "knock"
        case .invite: "invite"
        case .ban: "ban"
        }
    }

    /// The `room_member.membership` code.
    var stored: Membership {
        switch self {
        case .join: .join
        case .leave: .leave
        case .knock: .knock
        case .invite: .invite
        case .ban: .ban
        }
    }

    /// The user's own membership it means.
    var own: OwnMembership {
        switch self {
        case .join: .joined
        case .leave: .left
        case .knock: .knocked
        case .invite: .invited
        case .ban: .banned
        }
    }
}
