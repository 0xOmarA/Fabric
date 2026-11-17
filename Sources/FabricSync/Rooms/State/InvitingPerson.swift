package import FabricCore
internal import FabricProtocol
package import FabricStore

/// Who sent the account a pending invitation, as the invitation itself names them: the sender of the account's own
/// stripped member event, with the display name and picture their own stripped member event gives, and whether the
/// invitation says it opens a direct chat (`is_direct`). The name and picture are the inviter's choice and prove
/// nothing; the ID is the one fact a person can check, so every surface that names an inviter shows it too.
package struct InvitingPerson: Sendable, Hashable {
    /// The inviter's user ID.
    package let user: UserId
    /// The display name their stripped member event gives, as drawn (`DisplayNames.visible`) and trimmed; nil when absent
    /// or empty.
    package let name: String?
    /// The picture their stripped member event names.
    package let avatar: MxcUri?
    /// Whether the account's own member event marks the invitation as a direct chat.
    package let direct: Bool

    /// A person from their parts.
    package init(user: UserId, name: String?, avatar: MxcUri?, direct: Bool) {
        self.user = user
        self.name = name
        self.avatar = avatar
        self.direct = direct
    }

    /// The inviter of the invitation whose stripped state is `stripped`, sent by `inviter` to `account`.
    static func read(inviter: UserId, account: UserId, stripped: StrippedState) -> InvitingPerson {
        let member = stripped.content(type: StateTypes.member, stateKey: inviter.rawValue).flatMap { try? MemberContent(json: $0) }
        let own = stripped.content(type: StateTypes.member, stateKey: account.rawValue).flatMap { try? MemberContent(json: $0) }
        let name = member?.displayName.map(DisplayNames.visible).map { String($0.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed()) }
        return InvitingPerson(user: inviter, name: name.flatMap { $0.isEmpty ? nil : $0 }, avatar: member?.avatarUrl, direct: own?.isDirect == true)
    }
}

/// What the account knows of an inviter before it answers (the lead's rule for invitations, hostile-input A6): whether
/// it shares a conversation with them, and whether they carry the name or picture of someone else the account shares
/// a conversation with or has verified.
package struct InviterStanding: Sendable, Hashable {
    /// Whether the account and the inviter are both joined to some room.
    package let sharesConversation: Bool
    /// Someone else the account knows whose name or picture the inviter carries; nil when nobody.
    package let resembles: KnownPerson?

    /// A standing from its parts.
    package init(sharesConversation: Bool, resembles: KnownPerson?) {
        self.sharesConversation = sharesConversation
        self.resembles = resembles
    }
}

/// A person the account knows: a member of a room it has joined, or someone it verified.
package struct KnownPerson: Sendable, Hashable {
    /// Their user ID.
    package let user: UserId
    /// Their display name where the account knows them; nil when they have none.
    package let name: String?

    /// A person from their parts.
    package init(user: UserId, name: String?) {
        self.user = user
        self.name = name
    }
}

extension RoomFacts {
    /// Who invited the account to `room`, as the invitation names them; nil for a room that is no pending invitation
    /// or whose invitation names no inviter.
    package func invitingPerson<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure) -> InvitingPerson? {
        guard case .interned(let nid) = try txn.lookup(room), let invite = try txn.query(InviteRowQuery.byRoom, nid).first, invite.kind == .invite,
            let inviter = try txn.query(InviterQuery.byRoom, Parameters(nid)).first?.inviter
        else {
            return nil
        }
        return InvitingPerson.read(inviter: inviter, account: account, stripped: StrippedState(bytes: invite.stripped))
    }

    /// What the account knows of `person`: whether it shares a joined room with them, and the first other person, a
    /// joined member of a room the account has joined or a user it verified, whose display name looks like theirs (the
    /// look-alike keys of hostile-input A8, `DisplayNames.key`, which `room_member.name_fold` holds) or whose picture is
    /// theirs.
    package func standing(of person: InvitingPerson, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> InviterStanding {
        guard case .interned(let me) = try snapshot.lookup(account) else {
            return InviterStanding(sharesConversation: false, resembles: nil)
        }
        let them: UserNid? =
            switch try snapshot.lookup(person.user) {
            case .interned(let nid): nid
            case .notInterned: nil
            }
        var shares = false
        if let them {
            shares = try !snapshot.query(SharedJoinedRoomsQuery.between, Parameters(me, them)).isEmpty
        }
        let other = them?.value ?? -1
        var resembles: KnownPerson?
        if let name = person.name, let key = MemberNameKey.of(name)?.text {
            resembles = try snapshot.query(KnownPersonQuery.coMemberNamed, Parameters(me.value, key, other)).first?.person
            if resembles == nil {
                resembles = try snapshot.query(KnownPersonQuery.verifiedNamed, Parameters(me.value, key, other)).first?.person
            }
        }
        if resembles == nil, let avatar = person.avatar {
            resembles = try snapshot.query(KnownPersonQuery.coMemberPictured, Parameters(me.value, avatar.rawValue, other)).first?.person
            if resembles == nil {
                resembles = try snapshot.query(KnownPersonQuery.verifiedPictured, Parameters(me.value, avatar.rawValue, other)).first?.person
            }
        }
        return InviterStanding(sharesConversation: shares, resembles: resembles)
    }
}

/// People the account knows whose look-alike key (`name_fold`) or picture is a given one, other than the account and one
/// excluded user (the inviter): joined members of the rooms the account has joined, through `room_member_by_user` and
/// `room_member_by_fold`; and users whose master key the account verified (`identity_pin.state` 2), with their name
/// from any room the store holds them in. Read once per change of an invitation's standing, never per frame.
private enum KnownPersonQuery: StoreQuery {
    /// A joined member of a room the account joined, by display name.
    case coMemberNamed
    /// A verified user, by display name.
    case verifiedNamed
    /// A joined member of a room the account joined, by picture.
    case coMemberPictured
    /// A verified user, by picture.
    case verifiedPictured

    /// The account's user integer, the look-alike key or `mxc:` text, and the user integer left out.
    typealias Bindings = Parameters<Int64, String, Int64>
    /// The person.
    typealias Row = KnownPersonRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .coMemberNamed:
            """
            SELECT o.user_id, o.display_name FROM room_member AS mine
            JOIN room_member AS o ON o.room_nid = mine.room_nid AND o.name_fold = ?2 AND o.membership = 1
            WHERE mine.user_nid = ?1 AND mine.membership = 1 AND o.user_nid <> ?1 AND o.user_nid <> ?3
            ORDER BY o.user_id LIMIT 1
            """
        case .verifiedNamed:
            """
            SELECT o.user_id, o.display_name FROM identity_pin AS p
            JOIN room_member AS o ON o.user_nid = p.user_nid AND o.name_fold = ?2
            WHERE p.state = 2 AND o.user_nid <> ?1 AND o.user_nid <> ?3
            ORDER BY o.user_id LIMIT 1
            """
        case .coMemberPictured:
            """
            SELECT o.user_id, o.display_name FROM room_member AS mine
            JOIN room_member AS o ON o.room_nid = mine.room_nid AND o.avatar_mxc = ?2 AND o.membership = 1
            WHERE mine.user_nid = ?1 AND mine.membership = 1 AND o.user_nid <> ?1 AND o.user_nid <> ?3
            ORDER BY o.user_id LIMIT 1
            """
        case .verifiedPictured:
            """
            SELECT o.user_id, o.display_name FROM identity_pin AS p
            JOIN room_member AS o ON o.user_nid = p.user_nid AND o.avatar_mxc = ?2
            WHERE p.state = 2 AND o.user_nid <> ?1 AND o.user_nid <> ?3
            ORDER BY o.user_id LIMIT 1
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One known person's row.
private struct KnownPersonRow: Sendable, SQLRowDecodable {
    /// The person.
    let person: KnownPerson

    /// Decodes `user_id, display_name`; stored text that is no longer a user ID is `corruptRow(.outOfRange)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let text = try row.text(0)
        let user: UserId
        do {
            user = try UserId(text)
        } catch {
            throw row.failure(0, .outOfRange)
        }
        person = KnownPerson(user: user, name: try row.optionalText(1))
    }
}
