package import FabricCore
internal import FabricJSON
package import FabricStore

/// Reads of the summary projection's outputs inside a reader snapshot, for repositories (room list, header,
/// notification bodies, search) and tests (DC 10, 21.1).
///
/// Each read takes its caller's snapshot, so a list page and the summaries beside it describe one store
/// version. A room the projection has not summarised is `notSummarised`, never a default summary.
///
/// ```swift
/// if case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) {
///     header.title = summary.displayName
/// }
/// ```
package enum RoomSummaryRead {
    /// The summary of `room`.
    package static func summary(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomSummaryLookup {
        guard case .interned(let nid) = try snapshot.lookup(room),
            let value = try snapshot.query(StoredRoomSummaryQuery.ofRoom, nid).first?.value(in: snapshot)
        else {
            return .notSummarised
        }
        return .summarised(try RoomSummaryRecord(value, in: snapshot))
    }

    /// The disambiguated name of `user` in `room` (DC 9.3), `nil` when the projection has not named the member. A person
    /// the room's current members do not hold (members are loaded lazily: the sender of an older page, of a message
    /// reached by a link, in a large room whose list was never fetched) is named by the member event this Mac stored
    /// for display (`member_profile_seen`, the members a page or a context answer carried, or a sender's lookup), as
    /// the server named them there: without it such a person showed as their Matrix ID in their messages, the replies
    /// to them and the mentions of them, while their profile card, which asks the server, showed their name.
    package static func memberName(of user: UserId, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> MemberNameLookup
    {
        guard case .interned(let roomNid) = try snapshot.lookup(room), case .interned(let userNid) = try snapshot.lookup(user) else {
            return .notNamed
        }
        if let name = try snapshot.query(MemberDisplayQuery.name, Parameters(roomNid, userNid)).first {
            return .named(UserText(name))
        }
        guard try snapshot.query(MemberRowProbe.exists, Parameters(roomNid, userNid)).isEmpty,
            let name = try seenProfile(of: userNid, in: roomNid, snapshot: snapshot)?.name
        else {
            return .notNamed
        }
        return .named(UserText(name))
    }

    /// The `mxc:` avatar of `user`'s member event in `room`, `nil` when the member has none or the store holds no
    /// member event for them (DC 9.3): the picture a transcript row, a replies bar and a Seen by list show for them. A
    /// person the room's current members do not hold has the picture of the member event this Mac stored for display
    /// (`memberName(of:in:snapshot:)`).
    package static func memberAvatar(of user: UserId, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MxcUri? {
        guard case .interned(let roomNid) = try snapshot.lookup(room), case .interned(let userNid) = try snapshot.lookup(user) else {
            return nil
        }
        if let text = try snapshot.query(MemberAvatarQuery.avatar, Parameters(roomNid, userNid)).first {
            return try? MxcUri(text)
        }
        guard try snapshot.query(MemberRowProbe.exists, Parameters(roomNid, userNid)).isEmpty else {
            return nil
        }
        return try seenProfile(of: userNid, in: roomNid, snapshot: snapshot)?.avatar
    }

    /// The name and picture of the member event stored for display of `user` in `room`, when there is one.
    private static func seenProfile(of user: UserNid, in room: RoomNid, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> SeenMemberProfile?
    {
        guard let content = try snapshot.query(SeenMemberProfileQuery.content, Parameters(room, user)).first,
            let root = try? JSONDocument.parse(content).root
        else {
            return nil
        }
        let name = (try? root.member("displayname").string()).flatMap { text -> String? in
            text.contains { !$0.isWhitespace } ? text : nil
        }
        let avatar = (try? root.member("avatar_url").string()).flatMap { try? MxcUri($0) }
        return SeenMemberProfile(name: name, avatar: avatar)
    }
}

/// The name and picture a member event stored for display carries.
private struct SeenMemberProfile {
    /// Its `displayname`, when it has a visible one.
    let name: String?
    /// Its `avatar_url`, when it is an `mxc:` URI.
    let avatar: MxcUri?
}

/// Whether the room's current members hold a row of a person.
enum MemberRowProbe: StoreQuery {
    /// By room and user.
    case exists

    /// The room and the member.
    typealias Bindings = Parameters<RoomNid, UserNid>
    /// Any value.
    typealias Row = Int64

    /// The SQL; `room_member`'s primary key.
    var sql: StaticString { "SELECT 1 FROM room_member WHERE room_nid = ? AND user_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per sender of a page the members do not name.
    var heat: StatementHeat { .hot }
}

/// The content of the member event stored for display of a person (`member_profile_seen`).
enum SeenMemberProfileQuery: StoreQuery {
    /// By room and user.
    case content

    /// The room and the person.
    typealias Bindings = Parameters<RoomNid, UserNid>
    /// The content's bytes.
    typealias Row = [UInt8]

    /// The SQL; `member_profile_seen`'s primary key.
    var sql: StaticString { "SELECT content FROM member_profile_seen WHERE room_nid = ? AND user_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per sender of a page the members do not name.
    var heat: StatementHeat { .hot }
}

/// The stored avatar of one member (hot: per sender of a timeline page), seeking `room_member`'s primary key.
enum MemberAvatarQuery: StoreQuery {
    /// By room and user.
    case avatar

    /// The room and the member.
    typealias Bindings = Parameters<RoomNid, UserNid>
    /// The `mxc:` text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT avatar_mxc FROM room_member WHERE room_nid = ? AND user_nid = ? AND avatar_mxc IS NOT NULL" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per sender of a page.
    var heat: StatementHeat { .hot }
}

/// Whether a room has a summary.
package enum RoomSummaryLookup: Sendable, Equatable {
    /// The summary.
    case summarised(RoomSummaryRecord)
    /// The room has no summary row (unknown, or not summarised yet).
    case notSummarised
}

/// Whether a member has a disambiguated name.
package enum MemberNameLookup: Sendable, Equatable {
    /// The name.
    case named(UserText)
    /// No `member_display` row.
    case notNamed
}

/// One room's summary as consumers read it (DC 3.5).
package struct RoomSummaryRecord: Sendable, Equatable {
    /// The display name, before localisation.
    package let displayName: RoomDisplayName
    /// The room's avatar, or its only hero's.
    package let avatar: MxcUri?
    /// Room, space, or another type.
    package let kind: RoomKind
    /// Whether the room is a direct chat.
    package let directness: Directness
    /// The encryption state as the list shows it.
    package let encryption: EncryptionDisplay
    /// The latest item.
    package let latest: LatestItemRecord
    /// What the preview shows.
    package let preview: SummaryPreview
    /// The activity key.
    package let activity: ActivityKey
    /// The room's outgoing state.
    package let sendQueue: SendQueueState
    /// The room's tags.
    package let tags: RoomTags
    /// The room `m.room.create` names as its predecessor.
    package let predecessor: RoomId?
    /// The replacement room of a valid tombstone.
    package let successor: RoomId?
    /// Whether the room is degraded.
    package let health: SummaryHealth

    /// The record of a stored value, resolving integers to identifiers.
    init(_ value: SummaryRowValue, in snapshot: borrowing ReadTransaction) throws(StoreFailure) {
        displayName = value.name.displayName
        avatar = value.avatar
        kind = value.kind
        directness = value.directness
        encryption = value.encryption
        latest =
            switch value.latest {
            case .none: .none
            case .event(let nid): try Self.event(nid, in: snapshot)
            case .outgoing(let transaction): .outgoing(transaction)
            }
        preview = value.preview
        activity = value.activity
        sendQueue = value.sendQueue
        tags = value.tags
        predecessor = try Self.room(value.predecessor, column: "room_summary.predecessor_nid", in: snapshot)
        successor = try Self.room(value.successor, column: "room_summary.successor_nid", in: snapshot)
        health = value.health
    }

    /// The latest event's ID; a row naming an integer `event_ref` lacks is `corruptRow`.
    private static func event(_ nid: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> LatestItemRecord {
        guard case .interned(let id) = try snapshot.identifier(of: nid) else {
            throw .corruptRow(RowLocation(module: .sync, column: "room_summary.latest_event_nid", defect: .missingColumn))
        }
        return .event(id)
    }

    /// A linked room's ID.
    private static func room(_ reference: RoomReference?, column: String, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> RoomId?
    {
        switch reference {
        case .none: return nil
        case .notInterned(let room)?: return room
        case .interned(let nid)?:
            guard case .interned(let id) = try snapshot.identifier(of: nid) else {
                throw .corruptRow(RowLocation(module: .sync, column: column, defect: .missingColumn))
            }
            return id
        }
    }
}

/// A room's latest item as consumers read it.
package enum LatestItemRecord: Sendable, Hashable {
    /// Nothing to show.
    case none
    /// A placed event.
    case event(EventId)
    /// An outgoing item, shown with its phase from `OutgoingRepository`.
    case outgoing(TransactionId)
}
