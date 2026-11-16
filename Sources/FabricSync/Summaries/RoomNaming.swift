package import FabricCore

/// The one display-name function of DC 10.2, used by the room list, the header, notifications, search and
/// Spotlight (Law 18, `oneImplementationPerConcern`).
///
/// The rules, in order: for a direct-chat invitation, its inviter (the other party); a valid non-empty
/// `m.room.name` (whitespace trimmed); the valid canonical alias; for an invite or knock, the inviter; up to five
/// heroes with the count of further members while anyone else is joined or invited; "empty" with the names of members who left once the room is known to hold nobody else;
/// the room ID when nothing else is known. `RoomNameFacts` are read from the store by
/// `RoomNameFacts.read(room:account:in:)`, so the summary projection and an on-demand caller (PN's notification
/// builder) compute the same value.
///
/// ```swift
/// let facts = try RoomNameFacts.read(room: nid, account: me, in: snapshot)
/// let name = RoomNaming.displayName(facts)   // .heroes(["Alice", "Bob"], others: 3)
/// ```
package enum RoomNaming {
    /// The most heroes a name lists (spec: up to five).
    package static let heroLimit = 5

    /// The display name of a room with `facts`.
    package static func displayName(_ facts: RoomNameFacts) -> RoomDisplayName {
        resolve(facts).displayName
    }

    /// The display name with its texts as read from state (the projection's form).
    static func resolve(_ facts: RoomNameFacts) -> ResolvedRoomName {
        // A direct-chat invitation names its other party, the inviter, whatever name its stripped state carries: the
        // inviter chooses that name, and a chat titled with someone else's name would pass for them (hostile-input A6).
        if case .invitedToDirectChat(let inviter) = facts.invitation {
            return .invitedBy(inviter)
        }
        if let name = facts.name {
            return .named(name)
        }
        if let alias = facts.alias {
            return .alias(alias)
        }
        if case .invited(let inviter) = facts.invitation {
            return .invitedBy(inviter)
        }
        switch facts.members {
        case .known(let members) where members.othersPresent > 0 && !members.heroes.isEmpty:
            let heroes = members.heroes.prefix(heroLimit).map(\.name)
            return .heroes(heroes, others: max(0, members.othersPresent - heroes.count))
        case .known(let members) where members.othersPresent == 0:
            return .empty(formerMembers: Array(members.formerMembers.prefix(heroLimit)))
        case .known, .unknown, .notConsulted:
            return .roomId(facts.room)
        }
    }
}

/// The inputs of `RoomNaming.displayName` (DC 10.2).
package struct RoomNameFacts: Sendable, Hashable {
    /// The room, the last resort.
    package let room: RoomId
    /// The `m.room.name` trimmed of surrounding whitespace, when valid and not empty.
    package let name: String?
    /// The canonical alias, when valid.
    package let alias: RoomAlias?
    /// Whether the user is invited (or knocked), with the inviter's name.
    package let invitation: NamingInvitation
    /// The other members as far as they are known.
    package let members: NamingMembers

    /// Facts from their parts.
    package init(room: RoomId, name: String?, alias: RoomAlias?, invitation: NamingInvitation, members: NamingMembers) {
        self.room = room
        self.name = name
        self.alias = alias
        self.invitation = invitation
        self.members = members
    }
}

/// Whether the user's membership is an invite or knock, which names the room by its inviter (DC 9.2).
package enum NamingInvitation: Sendable, Hashable {
    /// Joined, left or banned.
    case notInvited
    /// Invited or knocked; the inviter's display name, else their ID, else the room ID (DC 9.2 fallbacks).
    case invited(inviter: String)
    /// Invited to a direct chat (the invitation's `is_direct`); the inviter's display name, else their ID. The room is
    /// named by them before any name its stripped state carries.
    case invitedToDirectChat(inviter: String)
}

/// What is known about a room's other members for naming.
package enum NamingMembers: Sendable, Hashable {
    /// Nothing: no member list, no server hint.
    case unknown
    /// Not read: the room's name or alias names it before its members could.
    case notConsulted
    /// The heroes and counts.
    case known(NamingMemberFacts)
}

/// The other members of a room as naming reads them.
package struct NamingMemberFacts: Sendable, Hashable {
    /// Up to five other joined or invited members with their disambiguated names, in hero order.
    package let heroes: [NamingHero]
    /// How many members other than the user are joined or invited (local when the member list is complete,
    /// else the server's counts).
    package let othersPresent: Int
    /// Names of members who left, used once nobody else is present ("empty room, was ...").
    package let formerMembers: [String]

    /// Member facts from their parts.
    package init(heroes: [NamingHero], othersPresent: Int, formerMembers: [String]) {
        self.heroes = heroes
        self.othersPresent = othersPresent
        self.formerMembers = formerMembers
    }

    /// The heroes' user IDs, in hero order.
    var heroUsers: [UserId] { heroes.map(\.user) }
}

/// One hero of a room name.
package struct NamingHero: Sendable, Hashable {
    /// The member.
    package let user: UserId
    /// The member's disambiguated name (DC 9.3), or the user ID when the store has none.
    package let name: String

    /// A hero from its parts.
    package init(user: UserId, name: String) {
        self.user = user
        self.name = name
    }
}
