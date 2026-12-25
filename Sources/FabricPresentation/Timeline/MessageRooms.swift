package import FabricCore
internal import FabricE2EE
internal import FabricStore
package import FabricSync

/// A conversation's name and access mark above mentions, unread messages and thread cards.
nonisolated package struct ConversationHeading: Sendable, Equatable {
    /// Its name, when the store has summarised it.
    package let name: RoomDisplayName?
    package let mark: ConversationMark
    /// A private join rule and an unencrypted room can coexist. An unknown
    /// summary says nothing about encryption.
    package let notEncrypted: Bool

    package init(name: RoomDisplayName?, mark: ConversationMark, notEncrypted: Bool = false) {
        self.name = name
        self.mark = mark
        self.notEncrypted = notEncrypted
    }
}

/// A person for a direct conversation, the access glyph for a room.
nonisolated package enum ConversationMark: Sendable, Equatable {
    /// A direct conversation.
    case person
    /// A room or space and its access glyph.
    case room(RoomAccessGlyph)
}

/// Names and faces belong to one room and one account. A snapshot owns its lookups,
/// including misses, and never lends them to a later page.
nonisolated final class RoomNames {
    /// Members can use a different name and avatar in each room.
    let room: RoomId
    /// Identifies the current user for sender labels.
    let account: UserId

    /// Begin a fresh set of lookups for this snapshot.
    init(room: RoomId, account: UserId) {
        self.room = room
        self.account = account
    }

    /// The names read so far.
    private var known: [UserId: MemberNameLookup] = [:]
    /// The sender lines' asides read so far; a sender without one is remembered as `nil`.
    private var asides: [UserId: PersonAside?] = [:]
    /// The pictures read so far; a member without one is remembered as `nil`.
    private var pictures: [UserId: MxcUri?] = [:]
    /// The room summary and access mark, loaded on demand.
    private var heading: ConversationHeading?

    /// The same join-rule mark as Home. Only lists that draw a heading need the summary.
    func conversation(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ConversationHeading {
        if let heading { return heading }
        let access = RoomAccessGlyph(joinRule: try RoomFacts(account: account).joinRule(of: room, in: snapshot))
        let value: ConversationHeading
        switch try RoomSummaryRead.summary(of: room, in: snapshot) {
        case .summarised(let summary):
            value = ConversationHeading(
                name: summary.displayName, mark: summary.directness == .direct ? .person : .room(access), notEncrypted: summary.encryption == .unencrypted)
        case .notSummarised:
            value = ConversationHeading(name: nil, mark: .room(access))
        }
        heading = value
        return value
    }

    /// The picture of `user` in `room`, read at most once per page.
    func avatar(of user: UserId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MxcUri? {
        if let picture = pictures[user] {
            return picture
        }
        let picture = try RoomSummaryRead.memberAvatar(of: user, in: room, snapshot: snapshot)
        pictures[user] = .some(picture)
        return picture
    }

    /// The name of `user` in `room`, read at most once per page. A person who left, was removed or was banned has no
    /// display name in the room's state now, so the room names them by their bare user ID; their rows take the last
    /// name their member events carry instead (`DepartedMemberName`), the name their join and leave lines read.
    func name(of user: UserId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MemberNameLookup {
        if let name = known[user] {
            return name
        }
        var name = try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot)
        let bare = name == .notNamed || name == .named(UserText(user.rawValue))
        if bare, let departed = try DepartedMemberName.read(of: user, in: room, snapshot: snapshot) {
            name = .named(departed)
        }
        known[user] = name
        return name
    }

    /// The display name alone for a face, participant or pin label.
    func displayName(of user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> UserText? {
        if case .named(let value) = try name(of: user, snapshot: snapshot) { return value }
        return nil
    }

    /// What `user`'s sender line shows dimmed beside their name in `room` (`PersonAsides.inConversation`), read at most
    /// once per page.
    func aside(of user: UserId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PersonAside? {
        if let aside = asides[user] {
            return aside
        }
        let aside = try PersonAsides.inConversation(of: user, in: room, own: account, store: snapshot)
        asides[user] = .some(aside)
        return aside
    }
}

/// The interned rooms of one page. A new snapshot always starts with an empty cache.
nonisolated struct MessageRooms {
    /// Facts shared by all rows from a single conversation.
    struct Room {
        /// Local key for storage reads.
        let nid: RoomNid
        /// Determines whether to present events as server notices.
        let notices: ServerNoticeRoom
        /// Resolves messages and their senders with this room's encryption state.
        let events: SourceEventReader
    }

    /// Use the same account and trust decisions throughout the page.
    private let own: OwnDevice
    /// Resolved conversations, keyed by their Matrix identifiers.
    private var rooms: [RoomId: Room] = [:]

    /// Start a new page for the signed-in device.
    init(own: OwnDevice) {
        self.own = own
    }

    /// Return nil if the room is unknown without interning it during a read.
    mutating func room(_ id: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Room? {
        if let cached = rooms[id] { return cached }
        guard case .interned(let nid) = try snapshot.lookup(id) else { return nil }
        let room = Room(
            nid: nid, notices: try ServerNoticeRoom.of(nid, in: snapshot),
            events: SourceEventReader(room: id, own: own, clear: try ClearArrival.room(nid, in: snapshot)))
        rooms[id] = room
        return room
    }
}
