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
/// users, and queues `sync.refreshRoomState` for the rooms shared with an unignored user (DC 9.9); `m.invite_permission_config`
/// marks every invited room when it turns the blocking of invitations on or off, since `InviteVisibility` hides or
/// shows all of them (DC 9.2). An event that does not decode is skipped: without a type it has no key.
package enum GlobalAccountData {
    /// Writes `events` in order (push rules first, as the normaliser ordered them); the refreshes an unignore asks
    /// for are created through `creator` under `trace`, the response's.
    package static func write(
        _ events: [Decoded<AccountDataEvent>], creator: IntentCreator, trace: TraceID, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        for case .valid(let event, _) in events {
            let type = event.type.rawValue
            let effect: StatementEffect
            switch type {
            case AccountDataNames.pushRules: effect = .changes([.pushRules: [.account]])
            case AccountDataNames.invitePermission: effect = .changes([.accountData: try InviteBlocking.scopes(replacingWith: event.content, in: txn)])
            default: effect = .changes([.accountData: [.account]])
            }
            try txn.execute(GlobalDocumentUpsert.document, Parameters(type, event.content.raw.bytes), effect: effect)
            switch type {
            case AccountDataNames.direct: try DirectEntries.replace(with: event.content, in: &txn)
            case AccountDataNames.ignoredUsers: try IgnoredUserList.replace(with: event.content, creator: creator, trace: trace, in: &txn)
            default: break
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
/// The rows are the only change: timelines and reaction counts leave an ignored user's events out when they are
/// read (`TimelineWindows`, `RelationsRead`), so ignoring and unignoring rewrite no event, relation or aggregate.
enum IgnoredUserList {
    /// Replaces the rows with the keys of `ignored_users`; each removed or added user marks `accountData` at the
    /// account and at the rooms whose display depends on that user: invites they sent (also `membership`, so the
    /// room list hides or shows them), DMs with them, and the joined rooms they are joined to, whose open timelines
    /// read again. Each removed user also queues
    /// `sync.refreshRoomState` for every joined room they are joined to, and for no other room: the server
    /// withheld their events while they were ignored, and a refresh of those rooms is all an unignore costs,
    /// never a resync of the account (DC 9.9, STARTUP-05). A refresh already live for a room is reused.
    static func replace(
        with content: EventContentView, creator: IntentCreator, trace: TraceID, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let users = (try? content.view.member("ignored_users").members())?.compactMap { try? UserId($0.key.rawValue) } ?? []
        var after: Set<UserNid> = []
        for user in users {
            after.insert(try txn.intern(user))
        }
        let before = Set(try txn.query(IgnoredUserRowsQuery.all, NoBindings()))
        var refreshed: Set<RoomId> = []
        for user in before.subtracting(after) {
            let rooms = try IgnoredUserRooms(of: user, in: txn)
            try txn.execute(IgnoredUserWrite.delete, user, effect: rooms.effect)
            refreshed.formUnion(rooms.shared)
        }
        for user in after.subtracting(before) {
            try txn.execute(IgnoredUserWrite.insert, user, effect: try IgnoredUserRooms(of: user, in: txn).effect)
        }
        for room in refreshed.sorted(by: { $0.rawValue < $1.rawValue }) {
            _ = try RefreshRoomStateKind.enqueue(room, creator: creator, trace: trace, in: &txn)
        }
    }
}

/// The rooms whose display depends on one user whose ignored state changes.
private struct IgnoredUserRooms {
    /// Rooms the user invited the account to.
    let invites: [RoomId]
    /// Rooms a DM entry names for the user.
    let directs: [RoomId]
    /// Joined rooms the user is joined to.
    let shared: [RoomId]

    /// Reads the three sets.
    init(of user: UserNid, in txn: borrowing WriteTransaction) throws(StoreFailure) {
        invites = try txn.query(IgnoredUserRoomsQuery.invites, user).compactMap { try? RoomId($0) }
        directs = try txn.query(IgnoredUserRoomsQuery.directs, user).compactMap { try? RoomId($0) }
        shared = try txn.query(IgnoredUserRoomsQuery.shared, user).compactMap { try? RoomId($0) }
    }

    /// The marks of the change: `accountData` at the account and at every room, and `membership` at the invites,
    /// whose listing depends on the inviter's ignored state: `RoomListOrder` reads membership, not account data, so
    /// this is the mark that shows or hides the invite in the same commit (DC 4.2 "Account-scope changes", 10.5).
    var effect: StatementEffect {
        var marks: [InputKind: Set<DirtyScope>] = [.accountData: Set([DirtyScope.account] + (invites + directs + shared).map(DirtyScope.room))]
        if !invites.isEmpty {
            marks[.membership] = Set(invites.map(DirtyScope.room))
        }
        return .changes(marks)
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
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
