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
    package static func summary(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomSummaryLookup {
        guard case .interned(let nid) = try snapshot.lookup(room),
            let value = try snapshot.query(RoomSummarySQL.byRoom, nid).first?.value(in: snapshot)
        else {
            return .notSummarised
        }
        return .summarised(try RoomSummaryRecord(value, in: snapshot))
    }

    /// The display name the summary projection stored for `room`, also for a room it keeps no full summary of (an
    /// invitation, which the sidebar names by it); nil when it stored none.
    package static func storedDisplayName(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomDisplayName? {
        guard case .interned(let nid) = try snapshot.lookup(room), let bytes = try snapshot.query(packRoomNameQuery, nid).first else {
            return nil
        }
        return try EncodedRoomDisplayName(bytes: bytes).decoded()
    }

    /// The name of `user` in `room` as every surface but the room's own sender lines shows it: their display name alone
    /// (`PersonName`, lead 2026-11-23), `nil` when the projection has not named the member; what is shown beside it is
    /// `PersonAsides`'. A person
    /// the room's current members do not hold (members are loaded lazily: the sender of an older page, of a message
    /// reached by a link, in a large room whose list was never fetched) is named by the member event this Mac stored
    /// for display (`member_profile_seen`, the newest member event a page or a context answer carried, or a sender's
    /// lookup), as the server named them there: without it such a person showed as their Matrix ID in their messages,
    /// the replies to them and the mentions of them, while their profile card, which asks the server, showed their
    /// name.
    package static func memberName(of user: UserId, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> MemberNameLookup
    {
        try memberLabel(of: user, in: room, snapshot: snapshot).name
    }

    /// Keep the room's existing distinction even if only one of two namesakes appears on a page.
    /// Both facts come from the same stored display name, with no second membership lookup.
    package static func memberLabel(of user: UserId, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> (name: MemberNameLookup, showsUserID: Bool)
    {
        guard case .interned(let roomNid) = try snapshot.lookup(room), case .interned(let userNid) = try snapshot.lookup(user),
            let full = try toldApart(of: user, nid: userNid, in: roomNid, store: snapshot) else { return (.notNamed, false) }
        let name = PersonName.alone(full)
        return (.named(UserText(name)), name != full && full.hasSuffix(" (\(user.rawValue))"))
    }

    /// `memberName(of:in:snapshot:)` for a room and a person already interned, in a reader snapshot or in the
    /// writer's transaction (the notification ledger names a sender while it projects, from what this Mac holds). A
    /// name `apart` holds for (the ledger's: a name that reads as Fabric's own, hostile-input B19) shows with the user ID
    /// after it, once.
    package static func memberName<T: ReadableTransaction & ~Copyable>(
        of user: UserId, nid userNid: UserNid, in roomNid: RoomNid, store: borrowing T, apart: (String) -> Bool = { _ in false }
    ) throws(StoreFailure) -> MemberNameLookup {
        guard let name = try shownName(of: user, nid: userNid, in: roomNid, store: store) else {
            return .notNamed
        }
        return .named(UserText(apart(name) ? name + " (\(user.rawValue))" : name))
    }

    /// The text `memberName` wraps: the person's name alone (`PersonName`), nil when nothing names them.
    static func shownName<T: ReadableTransaction & ~Copyable>(of user: UserId, nid userNid: UserNid, in roomNid: RoomNid, store: borrowing T)
        throws(StoreFailure) -> String?
    {
        try toldApart(of: user, nid: userNid, in: roomNid, store: store).map(PersonName.alone)
    }

    /// The room's disambiguated name of a member, else the name of the member event stored for display told apart from
    /// the present members' look-alike names; nil when neither names them.
    private static func toldApart<T: ReadableTransaction & ~Copyable>(of user: UserId, nid userNid: UserNid, in roomNid: RoomNid, store: borrowing T)
        throws(StoreFailure) -> String?
    {
        if let name = try store.query(MemberDisplaySQL.name, Parameters(roomNid, userNid)).first {
            return name
        }
        guard try store.query(DepartedMemberSQL.membership, Parameters(roomNid, userNid)).isEmpty,
            let name = try seenProfile(of: user, nid: userNid, in: roomNid, store: store)?.name
        else {
            return nil
        }
        guard let key = MemberNameKey.of(name),
            try store.query(presentLookAlikeQuery, Parameters(roomNid, key.text, userNid)).first != nil
        else {
            return name
        }
        return name + " (\(user.rawValue))"
    }

    /// The `mxc:` avatar of `user`'s member event in `room`, `nil` when the member has none or the store holds no
    /// member event for them (DC 9.3): the picture a transcript row, a replies bar and a Seen by list show for them. A
    /// person who left, was removed or was banned has the picture of their last membership in the room (their leave
    /// usually carries none), as their rows carry their last name (`DepartedMemberName`); a person the room's current
    /// members do not hold has the picture of the member event this Mac stored for display
    /// (`memberName(of:in:snapshot:)`).
    package static func memberAvatar(of user: UserId, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MxcUri? {
        guard case .interned(let roomNid) = try snapshot.lookup(room), case .interned(let userNid) = try snapshot.lookup(user) else {
            return nil
        }
        if let text = try snapshot.query(memberAvatarQuery, Parameters(roomNid, userNid)).first {
            return try? MxcUri(text)
        }
        guard let code = try snapshot.query(DepartedMemberSQL.membership, Parameters(roomNid, userNid)).first else {
            return try seenProfile(of: user, nid: userNid, in: roomNid, store: snapshot)?.avatar
        }
        guard let membership = Membership(rawValue: code), membership == .leave || membership == .ban else {
            return nil
        }
        return try LastMemberProfile.read(of: user, in: roomNid, store: snapshot)?.avatar
    }

    /// The name and picture of the member event stored for display of `user` in `room`, when there is one; when it is
    /// a leave or a ban (a page carried the person's departure), those of their last membership before it.
    private static func seenProfile<T: ReadableTransaction & ~Copyable>(of user: UserId, nid: UserNid, in room: RoomNid, store: borrowing T)
        throws(StoreFailure) -> MemberProfileFacts?
    {
        guard let content = try store.query(seenMemberProfileQuery, Parameters(room, nid)).first,
            let root = try? JSONDocument.parse(content).root
        else {
            return nil
        }
        if let profile = MemberProfileFacts(present: root) {
            return profile
        }
        if let member = try LastMemberProfile.read(of: user, in: room, store: store) {
            return member
        }
        return MemberProfileFacts(localMention: root)
    }
}

/// The name and picture a member event's content carries.
struct MemberProfileFacts {
    /// Its `displayname` as drawn (`DisplayNames.visible`), when something visible is left.
    let name: String?
    /// Its `avatar_url`, when it is an `mxc:` URI.
    let avatar: MxcUri?

    /// A local nonmember's profile contains a name only. It does not confer membership or supply an avatar.
    init?(localMention content: JSONView) {
        guard content["membership"] == nil, let displayname = try? content["displayname"]?.string() else {
            return nil
        }
        let visible = DisplayNames.visible(displayname)
        name = visible.contains { !$0.isWhitespace } ? visible : nil
        avatar = nil
    }

    /// The profile of `content` when it states a membership that shows a person (`join` or `invite`); nil for a leave,
    /// a ban, a knock or a content without a membership.
    init?(present content: JSONView) {
        guard let membership = try? content["membership"]?.string(), membership == "join" || membership == "invite" else {
            return nil
        }
        name = (try? content["displayname"]?.string()).map(DisplayNames.visible).flatMap { text -> String? in
            text.contains { !$0.isWhitespace } ? text : nil
        }
        avatar = (try? content["avatar_url"]?.string()).flatMap { try? MxcUri($0) }
    }
}

/// The profile of a person's last membership in a room that showed them (a join or an invite): the newest of their
/// stored member events that is one, or whose previous content (`unsigned.prev_content`, what a leave, a removal or
/// a ban replaced) is one. A profile they changed before leaving is the one kept: a picture they removed stays removed.
enum LastMemberProfile {
    /// The profile of `user`'s last membership in `room`, nil when none of their newest member events
    /// (`DepartedMemberName.searched`) shows one.
    static func read<T: ReadableTransaction & ~Copyable>(of user: UserId, in room: RoomNid, store: borrowing T) throws(StoreFailure)
        -> MemberProfileFacts?
    {
        for raw in try store.query(DepartedMemberSQL.newestEvents, Parameters(room, user.rawValue, DepartedMemberName.searched)) {
            guard let root = (try? JSONDocument.parse(raw))?.root else {
                continue
            }
            for content in [root["content"], root["unsigned"]?["prev_content"]] {
                if let content, let profile = MemberProfileFacts(present: content) {
                    return profile
                }
            }
        }
        return nil
    }
}

/// Whether a member other than one user, joined or invited now, has a display name that looks like a given one (hot:
/// per sender of a page the members do not name), through `room_member_by_fold`.
/// Per sender of a page the members do not name.
/// Any one such member.
/// Binds the room, the look-alike key (`DisplayNames.key`, as `name_fold` stores it) and the user left out.
/// `membership` codes 1 and 2 are `join` and `invite`.
private let presentLookAlikeQuery: some StoreQuery<Parameters<RoomNid, String, UserNid>, Int64> = SyncModule.query(
    """
    SELECT user_nid FROM room_member WHERE room_nid = ?1 AND name_fold = ?2 AND membership IN (1, 2) AND user_nid <> ?3
    LIMIT 1
    """
)

/// The content of the member event stored for display of a person (`member_profile_seen`).
/// Per sender of a page the members do not name.
/// Binds the room and the person.
/// `member_profile_seen`'s primary key.
private let seenMemberProfileQuery: some StoreQuery<Parameters<RoomNid, UserNid>, [UInt8]> = SyncModule.query(
    "SELECT content FROM member_profile_seen WHERE room_nid = ? AND user_nid = ?"
)

/// The stored avatar of one member (hot: per sender of a timeline page), seeking `room_member`'s primary key.
/// Per sender of a page.
/// Binds the room and the member.
/// The `mxc:` text.
private let memberAvatarQuery: some StoreQuery<Parameters<RoomNid, UserNid>, String> = SyncModule.query(
    "SELECT avatar_mxc FROM room_member WHERE room_nid = ? AND user_nid = ? AND avatar_mxc IS NOT NULL"
)

package enum RoomSummaryLookup: Sendable, Equatable {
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
    package let latest: LatestItemRecord
    package let preview: SummaryPreview
    /// The activity key.
    package let activity: ActivityKey
    /// The room's outgoing state.
    package let sendQueue: SendQueueState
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

/// The same short stretch of conversation should read alike in DMs and in Activity.
/// Return identities only. Each surface still decides which messages it can show.
nonisolated package enum TranscriptRules {
    /// A transcript run groups messages from the same person less than this far apart.
    package static let runInterval: Duration = .seconds(300)

    package static func before(_ event: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [EventId] {
        let slots = try snapshot.query(preceding, Parameters(event.rawValue, runInterval.components.seconds * 1_000))
        var events: [EventId] = []
        for slot in slots {
            guard let id = slot.event else { break }
            events.append(id)
        }
        return events
    }

    /// Two slots immediately before the preview, newest first, regardless of receipts.
    /// Keep a gap, another speaker or a different thread as a stop, never skip past one.
    private static let preceding: some StoreQuery<Parameters<String, Int64>, DirectPredecessor> = SyncModule.query(
        """
        SELECT CASE WHEN p.room_nid = e.room_nid AND p.sender_nid = e.sender_nid
                     AND p.type IN ('m.room.message', 'm.room.encrypted') AND p.redaction = 1
                     AND e.origin_ts - p.origin_ts BETWEEN 0 AND ?2 - 1
                     AND NOT EXISTS (SELECT 1 FROM event_thread WHERE event_nid = p.event_nid AND thread <> 1)
                    THEN r.event_id END
        FROM event_ref AS newest
        JOIN event AS e ON e.event_nid = newest.event_nid
        JOIN timeline_item AS last ON last.event_nid = e.event_nid
        JOIN timeline_item AS prior ON prior.sequence_id = last.sequence_id AND prior.order_key < last.order_key
        LEFT JOIN event AS p ON p.event_nid = prior.event_nid
        LEFT JOIN event_ref AS r ON r.event_nid = p.event_nid
        WHERE newest.event_id = ?1
          AND NOT EXISTS (SELECT 1 FROM event_thread WHERE event_nid = e.event_nid AND thread <> 1)
        ORDER BY prior.order_key DESC LIMIT 2
        """
    )
}

nonisolated private struct DirectPredecessor: SQLRowDecodable {
    let event: EventId?

    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.optionalText(0).flatMap { try? EventId($0) }
    }
}
