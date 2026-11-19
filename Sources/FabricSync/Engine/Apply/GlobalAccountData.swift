package import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricStore
package import FabricWork

/// Writes the global account data of a head segment (DC 6.4 step 4, 3.4, 4.2 "Account-scope changes").
///
/// Every document is stored as received, keyed by type. Three types are also decoded into the tables projections
/// read: `m.push_rules` marks `pushRules` (the unread counts evaluate this batch's events under the rules the batch
/// delivered and mark older unread events for a recount, never recounting inline); `m.direct` replaces
/// `direct_entry` and marks `accountData` at every room whose directness changed, so only those summaries are
/// recomputed; `m.ignored_user_list` replaces `ignored_user`, marks the rooms whose display depends on its changed
/// users, and queues `sync.refreshRoomState` for the rooms shared with an unignored user and `sync.unignoreRefetch` (or the
/// `sync.unignoreMembership` question that decides it) for the rooms that can lack the messages the server withheld
/// (DC 9.9); `m.invite_permission_config`
/// marks every invited room when it turns the blocking of invitations on or off, since `InviteVisibility` hides or
/// shows all of them (DC 9.2); `app.fabric.activity_lines` marks every summarised room when it changes whether
/// invitations or unsupported lines are hidden, which decides their previews (`PreviewActivityLines`). The rollback markers' documents go to `RollbackMarkerSync`. An event that does not
/// decode is skipped: without a type it has no key.
package enum GlobalAccountData {
    /// Writes `events` in order (push rules first, as the normaliser ordered them); the refreshes and refetches an
    /// unignore asks for are created through `creator` under `trace`, the response's, and `serverTime` (the response's
    /// `Date`) is recorded as the time before which an unignored user's messages were withheld.
    package static func write(
        _ events: [Decoded<AccountDataEvent>], creator: IntentCreator, trace: TraceID,
        serverTime: Knowledge<ServerInstant> = .unknown(.notReportedByServer), in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        for case .valid(let event, _) in events {
            let type = event.type.rawValue
            let effect: StatementEffect
            switch type {
            case AccountDataNames.pushRules: effect = .changes([.pushRules: [.account]])
            case AccountDataNames.invitePermission: effect = .changes([.accountData: try InviteBlocking.scopes(replacingWith: event.content, in: txn)])
            case ActivityLinesDocument.type: effect = .changes([.accountData: try PreviewActivityLines.scopes(replacingWith: event.content, in: txn)])
            default: effect = .changes([.accountData: [.account]])
            }
            try txn.execute(GlobalDocumentUpsert.document, Parameters(type, event.content.raw.bytes), effect: effect)
            switch type {
            case AccountDataNames.direct: try DirectEntries.replace(with: event.content, in: &txn)
            case AccountDataNames.ignoredUsers:
                try IgnoredUserList.replace(with: event.content, creator: creator, trace: trace, serverTime: serverTime, in: &txn)
            default: try RollbackMarkerSync.received(type: type, content: event.content, creator: creator, trace: trace, in: &txn)
            }
        }
    }
}

/// The invites a change of `m.invite_permission_config` shows or hides (DC 9.2).
enum InviteBlocking {
    /// The marks of writing `content` as the new document: the account, and every room the user is invited to when
    /// the document now blocks invitations and the stored one did not, or the other way round. Content that does not
    /// decode allows invitations, as `InvitePermissionSetting.read` reads it.
    static func scopes(replacingWith content: EventContentView, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Set<DirtyScope> {
        let before = try InvitePermissionSetting.read(in: txn)
        let after = (try? InvitePermissionConfigContent(json: content.view)).map(InvitePermissionSetting.init) ?? .allowAll
        guard (before == .blockAll) != (after == .blockAll) else {
            return [.account]
        }
        let rooms = try txn.query(InvitedRoomsQuery.all, NoBindings()).compactMap { try? RoomId($0) }
        return Set([DirtyScope.account] + rooms.map(DirtyScope.room))
    }
}

/// Every room with a stored invite.
private enum InvitedRoomsQuery: StoreQuery {
    /// All of them.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A room ID.
    typealias Row = String

    /// The SQL; one row per pending invite or knock.
    var sql: StaticString { "SELECT r.room_id FROM room_invite AS i JOIN room_ref AS r ON r.room_nid = i.room_nid" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// `direct_entry`, decoded from `m.direct` (DC 9.5, 13.3): one row per (user key, room value) with malformed
/// entries kept, never dropped.
enum DirectEntries {
    /// Replaces the rows with the entries of `content`: each removed or added entry is its own statement, marking
    /// `accountData` at its room when the entry is valid, so exactly the rooms whose directness changed recompute.
    static func replace(with content: EventContentView, in txn: inout WriteTransaction) throws(StoreFailure) {
        let before = Set(try txn.query(DirectEntryRowsQuery.all, NoBindings()))
        let after = Set(entries(of: content))
        for entry in before.subtracting(after) {
            try txn.execute(DirectEntryWrite.delete, Parameters(entry.userKey, entry.roomKey, entry.validity), effect: entry.effect)
        }
        for entry in after.subtracting(before) {
            try txn.execute(DirectEntryWrite.insert, Parameters(entry.userKey, entry.roomKey, entry.validity), effect: entry.effect)
        }
    }

    /// The entries of an `m.direct` document: arrays per user key; a key that is not a user ID and an element that is
    /// not a room ID are kept with their validity.
    static func entries(of content: EventContentView) -> [DirectEntryRow] {
        guard let members = try? content.view.members() else {
            return []
        }
        return members.flatMap { member -> [DirectEntryRow] in
            let userValid = (try? UserId(member.key.rawValue)) != nil
            guard let elements = try? member.value.elements() else {
                return []
            }
            return elements.compactMap { element -> DirectEntryRow? in
                guard let text = try? element.string() else {
                    return DirectEntryRow(userKey: member.key.rawValue, roomKey: String(decoding: element.raw.bytes, as: UTF8.self), validity: .invalidRoomValue)
                }
                let validity: DirectEntryValidity =
                    !userValid ? .invalidUserKey : (try? RoomId(text)) == nil ? .invalidRoomValue : .valid
                return DirectEntryRow(userKey: member.key.rawValue, roomKey: text, validity: validity)
            }
        }
    }
}

/// `ignored_user`, decoded from `m.ignored_user_list` (DC 4.2, 9.9 "Ignored users").
///
/// The rows are the only primary change: timelines and reaction counts leave an ignored user's events out when they
/// are read (`TimelineWindows`, `RelationsRead`), so ignoring and unignoring rewrite no event, relation or aggregate.
/// The room list's preview is the one derived output that changes: an ignored user's message is no latest-event
/// candidate (`LatestEvent`), so the summary projection finds the pointer of every room this write marks again, in the
/// same commit, by the bounded scan from the newest item (`RoomSummary`, DC 10.3).
enum IgnoredUserList {
    /// Replaces the rows with the keys of `ignored_users`; each removed or added user marks `accountData` at the
    /// account and at the rooms whose display depends on that user: invites they sent (`RoomListOrder` hides or
    /// shows them), DMs with them, the joined rooms they are joined to, whose open timelines read again, and the
    /// rooms whose preview they can decide: rooms of the account's where they hold any membership (a user who sent the
    /// newest message and then left is still the preview), rooms whose preview shows their message (an ignore moves it
    /// off), and rooms where they have a message newer than the preview, or any message when there is no preview (an
    /// unignore can bring it back even where the store holds no member event of theirs). Each removed user also queues
    /// `sync.refreshRoomState` for every joined room they are joined to, and for no other room: the server
    /// withheld their events while they were ignored, and a refresh of those rooms is all the state an unignore costs,
    /// never a resync of the account (DC 9.9, STARTUP-05). A refresh already live for a room is reused.
    ///
    /// The server also withheld their messages, from the stream and from every page fetched while they were ignored, and
    /// never sends them later (spec `ignore_users.md`). So each removed user queues `sync.unignoreRefetch` for every joined
    /// room where the store holds any member event of theirs, and one `sync.unignoreMembership` that asks the server which
    /// of the other joined rooms with a partial member list they are in (they may be members the store has not seen) and
    /// queues the refetch of those alone, so a large account with lazily loaded members pays one question, or one small
    /// read per such room where the server cannot list shared rooms, rather than a page per room. A refetch's stop is the
    /// oldest main event placed since the user was ignored (`ignored_user.since_commit`; the earliest over the users removed
    /// at once), or the newest main event when none was, so its pages cover exactly the stretches the store filled while
    /// the user was ignored, plus the room's newest page; a room with no main event has nothing to refetch.
    ///
    /// Each removed user is also recorded in `unignored_user` with `serverTime` (else the newest stored event's
    /// timestamp): what they sent before it was withheld, so wherever such a message is placed later (this refetch, the
    /// first incremental sync after the unignore, a bootstrap snapshot, a page, a skeleton after a continuity loss) it is
    /// never presented (`UnignoredSenders`, DC 9.9).
    /// An added user's record is removed: while ignored, nothing of theirs is presented anyway.
    static func replace(
        with content: EventContentView, creator: IntentCreator, trace: TraceID, serverTime: Knowledge<ServerInstant>,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let users = (try? content.view.member("ignored_users").members())?.compactMap { try? UserId($0.key.rawValue) } ?? []
        var after: Set<UserNid> = []
        for user in users {
            after.insert(try txn.intern(user))
        }
        let before = Set(try txn.query(IgnoredUserRowsQuery.all, NoBindings()))
        var refreshed: Set<RoomId> = []
        var refetched: [RoomId: Int64] = [:]
        var asked: [(user: UserNid, since: Int64, rooms: [RoomId])] = []
        let partial = try txn.query(RefetchRoomsQuery.partialMembers, NoBindings()).compactMap { try? RoomId($0) }
        for user in before.subtracting(after) {
            let rooms = try IgnoredUserRooms(of: user, in: txn)
            let since = try txn.query(IgnoredSinceQuery.ofUser, user).first ?? 0
            try txn.execute(IgnoredUserWrite.delete, user, effect: rooms.effect)
            try UnignoredSenders.record(user, before: serverTime, in: &txn)
            refreshed.formUnion(rooms.shared)
            for room in rooms.membered {
                refetched[room] = min(refetched[room] ?? since, since)
            }
            let known = Set(rooms.membered)
            asked.append((user, since, partial.filter { !known.contains($0) }))
        }
        for user in after.subtracting(before) {
            try txn.execute(IgnoredUserWrite.insert, user, effect: try IgnoredUserRooms(of: user, in: txn).effect)
            try UnignoredSenders.forget(user, in: &txn)
        }
        for room in refreshed.sorted(by: { $0.rawValue < $1.rawValue }) {
            _ = try RefreshRoomStateKind.enqueue(room, creator: creator, trace: trace, in: &txn)
        }
        for (room, since) in refetched.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            guard let stop = try stop(of: room, since: since, in: txn) else {
                continue
            }
            _ = try UnignoreRefetchKind.enqueue(room, stop: stop, creator: creator, trace: trace, in: &txn)
        }
        for question in asked {
            guard case .interned(let user) = try txn.identifier(of: question.user) else {
                continue
            }
            var candidates: [RefetchCandidate] = []
            for room in question.rooms.sorted(by: { $0.rawValue < $1.rawValue }) where refetched[room] == nil {
                if let stop = try stop(of: room, since: question.since, in: txn) {
                    candidates.append(RefetchCandidate(room: room, stop: stop))
                }
            }
            if !candidates.isEmpty {
                _ = try UnignoreMembershipKind.enqueue(user, candidates: candidates, creator: creator, trace: trace, in: &txn)
            }
        }
    }

    /// The event a refetch of `room` pages back to: the oldest main event placed at or after commit `since`, else the
    /// newest main event; `nil` when the room has no main event.
    private static func stop(of room: RoomId, since: Int64, in txn: borrowing WriteTransaction) throws(StoreFailure) -> EventId? {
        guard case .interned(let roomNid) = try txn.lookup(room) else {
            return nil
        }
        var stop = try txn.query(RefetchStopQuery.oldestPlacedSince, Parameters(roomNid, since)).first
        if stop == nil {
            stop = try txn.query(RefetchNewestQuery.ofRoom, roomNid).first
        }
        return stop.flatMap { try? EventId($0) }
    }

    /// Whether the running transaction wrote the account's `m.ignored_user_list`, so which senders' messages can be a
    /// room's latest event may have changed (`RoomSummary`'s pointer start).
    static func written(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        try !txn.query(IgnoreListWrittenQuery.inPendingCommit, NoBindings()).isEmpty
    }
}

/// Whether the account's `m.ignored_user_list` was written by the running transaction (hot: once per summarised room;
/// a primary-key lookup of `account_data`).
private enum IgnoreListWrittenQuery: StoreQuery {
    /// Against the pending commit.
    case inPendingCommit

    /// No parameters.
    typealias Bindings = NoBindings
    /// A row exists when the document was written in the pending commit.
    typealias Row = Int64

    /// The SQL; the global document upsert stamps `updated_commit` with the pending commit.
    var sql: StaticString {
        """
        SELECT 1 FROM account_data
        WHERE scope = 1 AND room_nid = -1 AND type = 'm.ignored_user_list' AND updated_commit = (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per summarised room.
    var heat: StatementHeat { .hot }
}

/// The rooms whose display depends on one user whose ignored state changes.
private struct IgnoredUserRooms {
    /// Rooms the user invited the account to.
    let invites: [RoomId]
    /// Rooms a DM entry names for the user.
    let directs: [RoomId]
    /// Joined rooms the user is joined to.
    let shared: [RoomId]
    /// Rooms whose latest event the user's ignored state can decide: joined rooms where the user holds any membership,
    /// rooms whose stored preview is the user's event (what an ignore takes away), and rooms where the user has a placed
    /// main-sequence event newer than the stored pointer, or any when the room has no pointer (what an unignore can bring
    /// back, whether or not the store holds the user's member event).
    let previews: [RoomId]

    /// Joined rooms where the user holds any membership.
    let membered: [RoomId]

    /// Reads the five sets.
    init(of user: UserNid, in txn: borrowing WriteTransaction) throws(StoreFailure) {
        invites = try txn.query(IgnoredUserRoomsQuery.invites, user).compactMap { try? RoomId($0) }
        directs = try txn.query(IgnoredUserRoomsQuery.directs, user).compactMap { try? RoomId($0) }
        shared = try txn.query(IgnoredUserRoomsQuery.shared, user).compactMap { try? RoomId($0) }
        membered = try txn.query(IgnoredUserRoomsQuery.membered, user).compactMap { try? RoomId($0) }
        let deciding = try txn.query(IgnoredUserRoomsQuery.previewed, user) + txn.query(IgnoredUserRoomsQuery.newerThanPreview, user)
        previews = membered + deciding.compactMap { try? RoomId($0) }
    }

    /// The marks of the change: `accountData` at the account and at every room. At an invite it is the mark that
    /// hides or shows the invite in the same commit: `RoomListOrder` takes `accountData` and rewrites the entry of a
    /// room it marks, and the room list reads again on the entry's `roomListOrder` mark (DC 4.2 "Account-scope
    /// changes", 9.2). No membership changed, so none is marked. `pushRules` at every room where the user's events
    /// can count: the unread counts leave an ignored sender's events out, so those rooms are counted again in the same
    /// commit (`RoomLevelMark.coarse`; the owner's report of counts that reading does not clear).
    var effect: StatementEffect {
        .changes([
            .accountData: Set([DirtyScope.account] + (invites + directs + shared + previews).map(DirtyScope.room)),
            .pushRules: Set((shared + membered + previews).map(DirtyScope.room)),
        ])
    }
}

/// One `direct_entry` row.
struct DirectEntryRow: Sendable, Hashable, SQLRowDecodable {
    /// The key as in the document.
    let userKey: String
    /// The element as in the document.
    let roomKey: String
    /// Whether it is usable.
    let validity: DirectEntryValidity

    /// A row from its parts.
    init(userKey: String, roomKey: String, validity: DirectEntryValidity) {
        self.userKey = userKey
        self.roomKey = roomKey
        self.validity = validity
    }

    /// Decodes `user_key, room_key, validity`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        userKey = try row.text(0)
        roomKey = try row.text(1)
        validity = try row.code(DirectEntryValidity.self, 2)
    }

    /// The marks of adding or removing this entry: its room's directness, when the entry is valid.
    var effect: StatementEffect {
        guard validity == .valid, let room = try? RoomId(roomKey) else {
            return .bookkeeping
        }
        return .changes([.accountData: [.room(room)]])
    }
}

/// Upserts one global account-data document.
private enum GlobalDocumentUpsert: StoreStatement {
    /// The document of one type.
    case document

    /// Type and content bytes.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO account_data (scope, room_nid, type, content, decode, updated_commit)
        VALUES (1, -1, ?1, ?2, 1, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (scope, room_nid, type) DO UPDATE SET
          content = excluded.content, decode = excluded.decode, updated_commit = excluded.updated_commit
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads every `direct_entry` row.
private enum DirectEntryRowsQuery: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = DirectEntryRow

    /// The SQL; the table holds one row per DM entry.
    var sql: StaticString { "SELECT user_key, room_key, validity FROM direct_entry" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Removes or adds one `direct_entry` row.
private enum DirectEntryWrite: StoreStatement {
    /// Removes the entry.
    case delete
    /// Adds the entry.
    case insert

    /// User key, room key, validity.
    typealias Bindings = Parameters<String, String, DirectEntryValidity>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .delete: "DELETE FROM direct_entry WHERE user_key = ?1 AND room_key = ?2 AND validity = ?3"
        case .insert: "INSERT OR REPLACE INTO direct_entry (user_key, room_key, validity) VALUES (?1, ?2, ?3)"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads every ignored user.
private enum IgnoredUserRowsQuery: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One user.
    typealias Row = UserNid

    /// The SQL.
    var sql: StaticString { "SELECT user_nid FROM ignored_user" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// When the account began to ignore a user.
private enum IgnoredSinceQuery: StoreQuery {
    /// One user's row.
    case ofUser

    /// The user.
    typealias Bindings = UserNid
    /// `since_commit`.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT since_commit FROM ignored_user WHERE user_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The joined rooms whose member list the store holds only in part.
private enum RefetchRoomsQuery: StoreQuery {
    /// All of them.
    case partialMembers

    /// No parameters.
    typealias Bindings = NoBindings
    /// A room ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT r.room_id FROM room_meta AS rm JOIN room_ref AS r ON r.room_nid = rm.room_nid WHERE rm.own_membership = 1 AND rm.member_coverage = 1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The event a refetch pages back to: the oldest event of a room's main sequence placed at or after a commit (one scan of
/// the room's main items, which the refetch pages through anyway).
private enum RefetchStopQuery: StoreQuery {
    /// The oldest one.
    case oldestPlacedSince

    /// The room and the commit.
    typealias Bindings = Parameters<RoomNid, Int64>
    /// An event ID.
    typealias Row = String

    /// The SQL; main is `role = 1`, an event item `kind = 1`.
    var sql: StaticString {
        """
        SELECT r.event_id FROM timeline_sequence AS s
        JOIN timeline_item AS i ON i.sequence_id = s.sequence_id
        JOIN event_ref AS r ON r.event_nid = i.event_nid
        WHERE s.room_nid = ?1 AND s.role = 1 AND i.kind = 1 AND i.inserted_commit >= ?2
        ORDER BY i.order_key LIMIT 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The newest event of a room's main sequence.
private enum RefetchNewestQuery: StoreQuery {
    /// Of one room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// An event ID.
    typealias Row = String

    /// The SQL; main is `role = 1`, an event item `kind = 1`.
    var sql: StaticString {
        """
        SELECT r.event_id FROM timeline_sequence AS s
        JOIN timeline_item AS i ON i.sequence_id = s.sequence_id
        JOIN event_ref AS r ON r.event_nid = i.event_nid
        WHERE s.room_nid = ?1 AND s.role = 1 AND i.kind = 1
        ORDER BY i.order_key DESC LIMIT 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Removes or adds one ignored user.
private enum IgnoredUserWrite: StoreStatement {
    /// Removes the user.
    case delete
    /// Adds the user.
    case insert

    /// The user.
    typealias Bindings = UserNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .delete: "DELETE FROM ignored_user WHERE user_nid = ?1"
        case .insert: "INSERT OR IGNORE INTO ignored_user (user_nid, since_commit) VALUES (?1, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The rooms whose summaries depend on one user.
private enum IgnoredUserRoomsQuery: StoreQuery {
    /// Invites the user sent.
    case invites
    /// DM entries naming the user.
    case directs
    /// Rooms the account has joined where the user's membership is `join` (`room_member_by_user`).
    case shared
    /// Rooms the account has joined where the user holds any membership (`room_member_by_user`).
    case membered
    /// Rooms whose stored latest event the user sent (one row per summarised room).
    case previewed
    /// Rooms where the user has a placed event newer than the stored latest event in its sequence, or, for a room with
    /// no latest item, anywhere in the main sequence (one row per summarised room; the items after the pointer are read
    /// through the primary key, so the work is bounded by what follows each pointer).
    case newerThanPreview

    /// The user.
    typealias Bindings = UserNid
    /// A room ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .invites:
            "SELECT r.room_id FROM room_invite AS i JOIN room_ref AS r ON r.room_nid = i.room_nid WHERE i.inviter_nid = ?1"
        case .directs:
            "SELECT d.room_key FROM direct_entry AS d JOIN user_ref AS u ON u.user_id = d.user_key WHERE u.user_nid = ?1"
        case .shared:
            """
            SELECT r.room_id FROM room_member AS m
            JOIN room_meta AS rm ON rm.room_nid = m.room_nid
            JOIN room_ref AS r ON r.room_nid = m.room_nid
            WHERE m.user_nid = ?1 AND m.membership = 1 AND rm.own_membership = 1
            """
        case .membered:
            """
            SELECT r.room_id FROM room_member AS m
            JOIN room_meta AS rm ON rm.room_nid = m.room_nid
            JOIN room_ref AS r ON r.room_nid = m.room_nid
            WHERE m.user_nid = ?1 AND rm.own_membership = 1
            """
        case .previewed:
            """
            SELECT r.room_id FROM room_summary AS s
            JOIN event AS e ON e.event_nid = s.latest_event_nid
            JOIN room_ref AS r ON r.room_nid = s.room_nid
            WHERE e.sender_nid = ?1
            """
        case .newerThanPreview:
            """
            SELECT r.room_id FROM room_summary AS s
            JOIN room_ref AS r ON r.room_nid = s.room_nid
            WHERE (s.latest_kind = 2 AND EXISTS (
                SELECT 1 FROM timeline_item AS p
                JOIN timeline_item AS n ON n.sequence_id = p.sequence_id AND n.order_key > p.order_key
                JOIN event AS e ON e.event_nid = n.event_nid
                WHERE p.event_nid = s.latest_event_nid AND e.sender_nid = ?1))
              OR (s.latest_kind = 1 AND EXISTS (
                SELECT 1 FROM timeline_sequence AS q
                JOIN timeline_item AS n ON n.sequence_id = q.sequence_id
                JOIN event AS e ON e.event_nid = n.event_nid
                WHERE q.room_nid = s.room_nid AND q.role = 1 AND e.sender_nid = ?1))
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
