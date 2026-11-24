package import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
internal import FabricSync
internal import FabricWork

/// How the account left a room, read for the line the timeline and the room's pane show in place of the composer
/// (ES 1.4.7, DC 9.1, 9.10): a leave another user sent is a removal with its reason, whatever the room's guest access;
/// a guest's leave in its own name that this device did not request, in a room that no longer allows guests, is the
/// server ending the guest's membership; anything else is the member's line for leaving.
///
/// "Did not request" is read from the room's lane: a leave of this device still waiting there (pending, in flight or
/// parked) is the device's own. A leave the server answered is applied at once and its intent removed (DC 9.1), so a
/// guest's own finished leave in a room that already stopped allowing guests (only on a server that kept the guest
/// joined, tuwunel, EI T6) reads as the room stopping guests; that is the one case the store cannot tell apart.
///
/// ```swift
/// if case .left(let line) = try RoomDepartures.read(room, own: me, access: .guest, in: snapshot) { pane.show(line) }
/// ```
nonisolated package enum RoomDepartures {
    /// How the account of `own`, whose token is of `access`, stands in `room`.
    package static func read(_ room: RoomId, own: UserId, access: TokenAccess, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> RoomDepartureReading
    {
        guard case .known(.left) = try RoomFacts(account: own).ownMembership(of: room, in: snapshot), case .interned(let nid) = try snapshot.lookup(room)
        else {
            return .notLeft
        }
        guard let event = try memberEvent(of: own, in: nid, snapshot: snapshot) else {
            return .left(DepartureLine(departure: .left, removerName: nil))
        }
        let guestAccess: KnownGuestAccess =
            switch try RoomGuestAccess.read(of: room, in: snapshot) {
            case .known(.canJoin): .canJoin
            case .known(.forbidden), .known(.unrecognised), .confirmedAbsent, .unknown, .unavailable: .otherOrUnknown
            }
        let departure = RoomDeparture.of(
            leaveSender: event.sender, own: own, reason: event.reason, access: access, guestAccess: guestAccess,
            requestedHere: try leaveWaits(in: room, snapshot: snapshot))
        let removerName: UserText?
        switch departure {
        case .removed(let remover, _): removerName = try memberEvent(of: remover, in: nid, snapshot: snapshot)?.displayName
        case .left, .roomStoppedAllowingGuests: removerName = nil
        }
        return .left(DepartureLine(
            departure: departure, removerName: removerName, withdrewRequest: event.sender == own && event.previousMembership == .knock))
    }

    /// The member event of `user` in the room's state: its sender, reason and display name.
    private static func memberEvent(of user: UserId, in room: RoomNid, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> StoredMemberEvent? {
        guard let raw = try snapshot.query(MemberEventQuery.byUser, Parameters(room, user.rawValue)).first,
            let document = try? JSONDocument.parse(raw), let sender = try? document.root.decode(UserId.self, at: "sender"),
            let view = try? document.root.member("content"), let content = try? MemberContent(json: view)
        else {
            return nil
        }
        let previous = try? document.root.member("unsigned").member("prev_content").decode(MembershipState.self, at: "membership")
        return StoredMemberEvent(
            sender: sender, reason: content.reason.map(UserText.init), displayName: content.displayName.map(UserText.init),
            previousMembership: previous)
    }

    /// Whether a leave of this device still waits in the room's lane.
    private static func leaveWaits(in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        for bytes in try snapshot.query(LiveMembershipQuery.onLane, LaneKey.room(room).encoded) {
            guard let id = try? IntentID(bytes: bytes), case .found(let payload) = try IntentRecords.payload(of: id, as: MembershipKind.self, in: snapshot)
            else {
                continue
            }
            if case .leave = payload.action {
                return true
            }
        }
        return false
    }
}

/// What `RoomDepartures.read` found.
nonisolated package enum RoomDepartureReading: Sendable, Equatable {
    /// The account has not left the room (joined, invited, knocked, banned, or the room is not stored).
    case notLeft
    /// The account left it, as this line says.
    case left(DepartureLine)
}

/// The departure a left room shows, with the remover's name when another user removed the account.
nonisolated package struct DepartureLine: Sendable, Equatable {
    /// Why the account left.
    package let departure: RoomDeparture
    /// The display name the remover's member event holds, when another user removed the account and it holds one.
    package let removerName: UserText?
    /// Whether the account cancelled its pending request to join.
    package let withdrewRequest: Bool

    /// Carries the departure and the evidence used to present it.
    package init(departure: RoomDeparture, removerName: UserText?, withdrewRequest: Bool = false) {
        self.departure = departure
        self.removerName = removerName
        self.withdrewRequest = withdrewRequest
    }
}

/// An `m.room.member` event as the departure line reads it.
nonisolated private struct StoredMemberEvent {
    /// Who sent it.
    let sender: UserId
    /// The reason it states.
    let reason: UserText?
    /// The display name it states.
    let displayName: UserText?
    /// The membership this event replaced, when the server states it.
    let previousMembership: MembershipState?
}

/// A member's state event in a room.
nonisolated private enum MemberEventQuery: StoreQuery {
    /// By room and user.
    case byUser

    /// The room and the user ID.
    typealias Bindings = Parameters<RoomNid, String>
    /// The event's bytes.
    typealias Row = [UInt8]

    /// The SQL, through `room_state`'s primary key.
    var sql: StaticString {
        """
        SELECT e.raw FROM room_state AS s JOIN event AS e ON e.event_nid = s.event_nid
        WHERE s.room_nid = ?1 AND s.type = 'm.room.member' AND s.state_key = ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The membership intents of one lane that have not ended.
nonisolated private enum LiveMembershipQuery: StoreQuery {
    /// By the lane's stored key.
    case onLane

    /// The lane's key text.
    typealias Bindings = String
    /// The intent ID bytes.
    typealias Row = [UInt8]

    /// The SQL; states 1, 2 and 3 are pending, awaiting observation and parked.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE state IN (1, 2, 3) AND lane = ?1 AND kind = 'sync.membership'" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// The name a user's member events give, read when a profile lookup cannot name them: a server may refuse a guest's
/// token-less profile read (`M_MISSING_TOKEN`, 401 or 403), and the profile card then shows what the room's member
/// event holds, without the error (ES 1.4.7).
///
/// ```swift
/// let name = try StoredMemberNames.displayName(of: bob, in: snapshot)
/// ```
nonisolated package enum StoredMemberNames {
    /// The display name one of `user`'s current member events states, preferring a joined membership.
    package static func displayName(of user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> StoredMemberName {
        guard case .interned(let nid) = try snapshot.lookup(user), let name = try snapshot.query(MemberNameQuery.byUser, nid).first else {
            return .unnamed
        }
        return .named(UserText(name))
    }

    /// Whether the store holds a member event of `user` in any room: a person the account has met, whose profile opens
    /// without asking their server first.
    package static func isKnown(_ user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try snapshot.lookup(user) else {
            return false
        }
        return try snapshot.query(AnyMemberEventQuery.byUser, nid).first != nil
    }

    /// The name and picture `room`'s conversation shows for `user`, which the profile card and the person page opened from
    /// it show (the lead's decision of 2026-11-18: inside a conversation a person looks the same everywhere): the picture
    /// by the one picture rule of a person in a room (`RoomSummaryRead.memberAvatar`: their member event's, the last one
    /// a person who left had, or the one stored for display of a sender only older history holds), and the name their
    /// member event states, or for a person who left the last name they went by there (`DepartedMemberName`). Without
    /// `room`, or where the conversation states neither, the member event `profile(of:preferring:in:)` reads.
    package static func shown(of user: UserId, in room: RoomId?, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> StoredMemberProfile {
        let stored = try profile(of: user, preferring: room, in: snapshot)
        guard let room else {
            return stored
        }
        var name = stored.name
        if case .unnamed = name, let departed = try DepartedMemberName.read(of: user, in: room, snapshot: snapshot) {
            name = .named(departed)
        }
        let picture = try RoomSummaryRead.memberAvatar(of: user, in: room, snapshot: snapshot)
        return StoredMemberProfile(name: name, photo: picture.map(StoredMemberPhoto.photo) ?? stored.photo)
    }

    /// The name and photo one member event of `user`'s states, read together so they are always the same event's: the
    /// member event in `room` when the store holds one (the conversation the person was clicked in, where the person is
    /// named and pictured as that room shows them), else one of their current member events, preferring a joined
    /// membership. The profile card shows them, so its name and photo never come from two different rooms.
    package static func profile(of user: UserId, preferring room: RoomId?, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> StoredMemberProfile
    {
        guard case .interned(let userNid) = try snapshot.lookup(user) else {
            return StoredMemberProfile(name: .unnamed, photo: .noPhoto)
        }
        if let room, case .interned(let roomNid) = try snapshot.lookup(room),
            let row = try snapshot.query(MemberProfileInRoomQuery.inRoom, Parameters(roomNid, userNid)).first
        {
            return StoredMemberProfile(row)
        }
        guard let row = try snapshot.query(MemberProfileQuery.byUser, userNid).first else {
            return StoredMemberProfile(name: .unnamed, photo: .noPhoto)
        }
        return StoredMemberProfile(row)
    }
}

/// The name and photo of one stored member event.
nonisolated package struct StoredMemberProfile: Sendable, Equatable {
    /// The event's display name.
    package let name: StoredMemberName
    /// The event's photo.
    package let photo: StoredMemberPhoto

    /// A profile of these parts.
    package init(name: StoredMemberName, photo: StoredMemberPhoto) {
        self.name = name
        self.photo = photo
    }

    /// The profile one `room_member` row states; an `avatar_mxc` that is no longer an `mxc:` URI is no photo.
    init(_ row: MemberProfileRow) {
        name = row.name.map { .named(UserText($0)) } ?? .unnamed
        photo = row.avatar.flatMap { try? MxcUri($0) }.map { .photo($0) } ?? .noPhoto
    }
}

/// What the stored member events say of a user's photo.
nonisolated package enum StoredMemberPhoto: Sendable, Equatable {
    /// This photo.
    case photo(MxcUri)
    /// No stored member event states one.
    case noPhoto

    /// The photo, if any.
    package var uri: MxcUri? {
        if case .photo(let uri) = self {
            return uri
        }
        return nil
    }
}

/// What the stored member events say of a user's name.
nonisolated package enum StoredMemberName: Sendable, Equatable {
    /// This display name.
    case named(UserText)
    /// No stored member event names the user.
    case unnamed
}

/// A user's member event in one room, through the primary key (room_nid, user_nid).
nonisolated private enum MemberProfileInRoomQuery: StoreQuery {
    /// The room's member event of the user.
    case inRoom

    /// The room and the user.
    typealias Bindings = Parameters<RoomNid, UserNid>
    /// The name and the photo.
    typealias Row = MemberProfileRow

    /// The SQL.
    var sql: StaticString {
        "SELECT display_name, avatar_mxc FROM room_member WHERE room_nid = ?1 AND user_nid = ?2"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Any one of a user's member events, in the rooms' member index.
nonisolated private enum AnyMemberEventQuery: StoreQuery {
    /// By user.
    case byUser

    /// The user.
    typealias Bindings = UserNid
    /// The name and the photo, unread.
    typealias Row = MemberProfileRow

    /// The SQL, through `room_member_by_user` (user_nid, membership).
    var sql: StaticString {
        "SELECT display_name, avatar_mxc FROM room_member WHERE user_nid = ?1 LIMIT 1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One of a user's member events that names or pictures them, in the rooms' member index.
nonisolated private enum MemberProfileQuery: StoreQuery {
    /// By user, joined memberships first.
    case byUser

    /// The user.
    typealias Bindings = UserNid
    /// The name and the photo.
    typealias Row = MemberProfileRow

    /// The SQL, through `room_member_by_user` (user_nid, membership); membership 1 is `join`.
    var sql: StaticString {
        "SELECT display_name, avatar_mxc FROM room_member WHERE user_nid = ?1 AND (display_name IS NOT NULL OR avatar_mxc IS NOT NULL) ORDER BY membership LIMIT 1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One member event's `display_name` and `avatar_mxc`.
nonisolated struct MemberProfileRow: SQLRowDecodable, Sendable {
    /// The display name, when the event has one.
    let name: String?
    /// The photo's URI text, when the event has a valid one.
    let avatar: String?

    /// Decodes `display_name, avatar_mxc`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        name = try row.optionalText(0)
        avatar = try row.optionalText(1)
    }
}

/// A user's display names in the rooms' member index.
nonisolated private enum MemberNameQuery: StoreQuery {
    /// By user, joined memberships first.
    case byUser

    /// The user.
    typealias Bindings = UserNid
    /// A display name.
    typealias Row = String

    /// The SQL, through `room_member_by_user` (user_nid, membership); membership 1 is `join`.
    var sql: StaticString {
        "SELECT display_name FROM room_member WHERE user_nid = ?1 AND display_name IS NOT NULL ORDER BY membership LIMIT 1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
