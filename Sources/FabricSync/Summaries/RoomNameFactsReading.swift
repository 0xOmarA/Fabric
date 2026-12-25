internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// Reading `RoomNameFacts` from the store (DC 10.2): the name and alias from current state (or an invite's
/// stripped state), the inviter, and the heroes with the member counts.
///
/// Small groups with complete membership use a stable order across invitations and joins. Other rooms
/// use the server's `m.heroes` hint when present, else up to five joined or invited members other than
/// the user ordered by user ID; the count of others is local when the member list is complete and the
/// server's counts otherwise (Law 17: hints only where local knowledge is partial). The members are read only
/// when the room has neither a name nor an alias, so a named or aliased room never reads them; an invitation
/// still reads them, because an unnamed room's avatar is its only other member's (`RoomDescription`). Reading
/// them is bounded (Law 11): the count is the maintained `room_member_count` and the heroes are an index-ordered
/// read of at most five members per membership (`HeroQuery`).
extension RoomNameFacts {
    /// The facts of `room`, naming members through `names`.
    static func read<Store: SummaryReading & ~Copyable>(
        room: SummaryRoom, source: RoomStateSource, invite: InviteRecord?, names: MemberNameSource, in store: borrowing Store
    ) throws(StoreFailure) -> RoomNameFacts {
        let name = source.content("m.room.name").flatMap { try? RoomNameContent(json: $0) }.map { trimmed($0.name) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let alias = source.content("m.room.canonical_alias").flatMap { try? CanonicalAliasContent(json: $0) }?.alias
        let invitation = try invitation(room: room, source: source, invite: invite, in: store)
        let members: NamingMembers =
            switch (name, alias) {
            case (.none, .none): try members(room: room, names: names, in: store)
            case (.some, _), (_, .some): .notConsulted
            }
        return RoomNameFacts(room: room.id, name: name, alias: alias, invitation: invitation, members: members)
    }

    /// The inviter of an invite: the stripped member event's display name, else the inviter's ID, else the
    /// room ID (DC 9.2 fallbacks), marked as a direct-chat invitation when the account's own member event says
    /// `is_direct`. Knocks have no inviter.
    private static func invitation<Store: SummaryReading & ~Copyable>(
        room: SummaryRoom, source: RoomStateSource, invite: InviteRecord?, in store: borrowing Store
    ) throws(StoreFailure) -> NamingInvitation {
        guard room.meta.ownMembership == .invited else {
            return .notInvited
        }
        let stored = try invite?.inviter.map { nid throws(StoreFailure) in try store.identifier(of: nid) }
        let inviter: UserId? =
            switch stored {
            case .interned(let user)?: user
            case .notInterned?, .none: nil
            }
        guard let inviter else {
            return .invited(inviter: room.id.rawValue)
        }
        let displayName = source.content(StateTypes.member, stateKey: inviter.rawValue)
            .flatMap { try? MemberContent(json: $0) }?.displayName.map(trimmed)
        let named = displayName.flatMap { $0.isEmpty ? nil : $0 } ?? inviter.rawValue
        let own = source.content(StateTypes.member, stateKey: room.account.rawValue).flatMap { try? MemberContent(json: $0) }
        return own?.isDirect == true ? .invitedToDirectChat(inviter: named) : .invited(inviter: named)
    }

    /// The heroes and counts of `room`.
    private static func members<Store: SummaryReading & ~Copyable>(
        room: SummaryRoom, names: MemberNameSource, in store: borrowing Store
    ) throws(StoreFailure) -> NamingMembers {
        let hint = try store.query(SummaryInputSQL.serverHint, room.nid).first
        let hinted = (hint?.heroes).map { heroIDs(in: $0, excluding: room.account) } ?? []
        let local = Int(try store.query(SummaryInputSQL.otherMembers, Parameters(room.nid, room.accountNid)).first ?? 0)
        guard let othersPresent = othersPresent(coverage: room.meta.memberCoverage, hint: hint, local: local, hinted: hinted.count) else {
            return .unknown
        }
        // Servers may list only joined people in m.heroes, changing the audience the title
        // suggests on the first acceptance or reversing its order on the last. A complete
        // group that fits in the title can always name everyone from the membership index.
        let smallGroup: Bool
        if case .complete = room.meta.memberCoverage { smallGroup = (2...RoomNaming.heroLimit).contains(local) }
        else { smallGroup = false }
        let heroes: [NamingHero] =
            if hinted.isEmpty || smallGroup {
                try heroRows(.present, room: room, names: names, in: store)
            } else {
                try hinted.map { user throws(StoreFailure) in try hero(user, room: room, names: names, in: store) }
            }
        let former: [NamingHero] =
            if othersPresent > 0 {
                []
            } else if hinted.isEmpty {
                try heroRows(.former, room: room, names: names, in: store)
            } else {
                heroes
            }
        let formerNames = try former.map { hero throws(StoreFailure) in try formerName(of: hero, room: room, in: store) }
        return .known(NamingMemberFacts(heroes: othersPresent > 0 ? heroes : [], othersPresent: othersPresent, formerMembers: formerNames))
    }

    /// The name an empty room's title gives a person who was in it (lead, 2026-11-24): the display name of their newest
    /// stored member event in the room that names one, in its content or its `unsigned.prev_content` (a leave's or a
    /// removal's previous content is their last membership), as their message rows read it (`DepartedMemberName`), drawn
    /// as `DisplayNames.visible` of it (hostile-input A8); else the room's stored name for them when it is a display name;
    /// else the local part of their user ID, never the whole ID. The read is bounded: at most
    /// `DepartedMemberName.searched` member events each, through the member-event index, for at most five people.
    private static func formerName<Store: SummaryReading & ~Copyable>(
        of hero: NamingHero, room: SummaryRoom, in store: borrowing Store
    ) throws(StoreFailure) -> String {
        if let name = try DepartedMemberName.lastName(of: hero.user, in: room.nid, store: store).map(DisplayNames.visible),
            name.contains(where: { !$0.isWhitespace })
        {
            return name
        }
        if hero.name != hero.user.rawValue {
            return hero.name
        }
        return String(hero.user.rawValue.dropFirst().prefix { $0 != ":" })
    }

    /// How many members other than the user are present: the local count when the member list is complete,
    /// else the server's counts, else what the partial list and the hinted heroes show; nil when nothing is
    /// known.
    private static func othersPresent(coverage: Completeness, hint: ServerHintRow?, local: Int, hinted: Int) -> Int? {
        switch (coverage, hint) {
        case (.complete, _): local
        case (.partial, .some(let hint)) where hint.joined != nil || hint.invited != nil:
            max(0, Int(WireNumber.count(hint.joined ?? 0) + WireNumber.count(hint.invited ?? 0)) - 1)
        case (.partial, _) where local > 0 || hinted > 0: max(local, hinted)
        case (.partial, _): nil
        }
    }

    /// The members a hero query names, with their names.
    private static func heroRows<Store: SummaryReading & ~Copyable>(
        _ query: HeroQuery, room: SummaryRoom, names: MemberNameSource, in store: borrowing Store
    ) throws(StoreFailure) -> [NamingHero] {
        try store.query(query, Parameters(room.nid, room.accountNid)).map { row throws(StoreFailure) in
            NamingHero(user: row.id, name: try names.name(of: row.user, id: row.id, room: room.nid, in: store))
        }
    }

    /// A hinted hero with its name; a hero the store has never interned is named by its ID.
    private static func hero<Store: SummaryReading & ~Copyable>(
        _ user: UserId, room: SummaryRoom, names: MemberNameSource, in store: borrowing Store
    ) throws(StoreFailure) -> NamingHero {
        switch try store.lookup(user) {
        case .interned(let nid): NamingHero(user: user, name: try names.name(of: nid, id: user, room: room.nid, in: store))
        case .notInterned: NamingHero(user: user, name: user.rawValue)
        }
    }

    /// The valid user IDs of an `m.heroes` array other than the user, at most five; invalid entries are
    /// skipped (C88).
    private static func heroIDs(in bytes: [UInt8], excluding account: UserId) -> [UserId] {
        let elements = (try? JSONDocument.parse(bytes).root.elements()) ?? []
        let users = elements.compactMap { try? UserId(json: $0) }.filter { $0 != account }
        return Array(users.prefix(RoomNaming.heroLimit))
    }

    /// `text` without surrounding whitespace.
    /// `text` as drawn (`DisplayNames.visible`: nothing invisible or directional, hostile-input A8), trimmed of white space.
    private static func trimmed(_ text: String) -> String {
        let visible = DisplayNames.visible(text)
        return String(visible.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed())
    }
}

/// Where member names come from: the stored `member_display` rows (incremental runs, after their update) or
/// names computed in memory (an audit, which cannot write).
enum MemberNameSource: Sendable {
    /// `member_display`.
    case stored
    /// Names computed from the member index.
    case computed([UserNid: String])

    /// The name of `user` in `room`, its ID when no name is known.
    func name<Store: SummaryReading & ~Copyable>(of user: UserNid, id: UserId, room: RoomNid, in store: borrowing Store)
        throws(StoreFailure) -> String
    {
        switch self {
        case .stored: try store.query(MemberDisplaySQL.name, Parameters(room, user)).first ?? id.rawValue
        case .computed(let names): names[user] ?? id.rawValue
        }
    }
}
