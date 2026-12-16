internal import FabricStore

// The statements of the room-list order (DC 3.5, 10.5): point reads of a room's summary, membership and
// invite, and writes of its one `room_list_entry` row.

/// What the list reads of a room's summary (hot).
/// Per listed room.
enum ListSummaryQuery {
    /// Binds the room.
    static let ofRoom: some HotQuery<RoomNid, ListSummaryRow> = SyncModule.hotQuery(
        "SELECT tags, bump_commit, bump_ts, successor_nid, sidebar_name_key FROM room_sidebar_names WHERE room_nid = ?"
    )
}

/// The rooms whose tombstone names a room as their successor (hot): `apply` asks it for each changed room and each
/// predecessor found, to find the rooms whose entry depends on a changed room, namely those whose successor it is and
/// those on an upgrade loop through it (DC 9.8). It seeks `room_summary_successor`, so it reads the predecessors of
/// one room and never a row per stored room (Law 11).
/// Per changed room of a commit that touches the list's inputs.
enum ListPredecessorQuery {
    /// Binds the successor.
    /// `successor_nid IS NOT NULL` lets SQLite use the partial index without reading the bound value, so the
    /// statement is never re-prepared at rebinding.
    static let ofSuccessor: some HotQuery<RoomNid, RoomNid> = SyncModule.hotQuery(
        "SELECT room_nid FROM room_summary WHERE successor_nid = ?1 AND successor_nid IS NOT NULL"
    )
}

/// A room's own membership (hot).
/// Per listed room and per successor.
enum ListMembershipQuery {
    /// Binds the room.
    static let ofRoom: some HotQuery<RoomNid, Int64> = SyncModule.hotQuery("SELECT own_membership FROM room_meta WHERE room_nid = ?")
}

/// An invite's inviter and whether the user dismissed this invite (hot).
/// Per listed invite.
enum ListInviteQuery {
    /// Binds the room.
    /// The dismissal counts only while its digest names this invite (DC 9.2).
    static let ofRoom: some HotQuery<RoomNid, ListInviteRow> = SyncModule.hotQuery(
        """
        SELECT i.inviter_nid, d.room_nid IS NOT NULL FROM room_invite AS i
        LEFT JOIN invite_dismissal AS d ON d.room_nid = i.room_nid AND d.digest = i.digest
        WHERE i.room_nid = ?
        """
    )
}

/// Whether a user is ignored (hot).
/// Per listed invite.
enum IgnoredUserQuery {
    /// Binds the user.
    static let byUser: some HotQuery<UserNid, Int64> = SyncModule.hotQuery("SELECT user_nid FROM ignored_user WHERE user_nid = ?")
}

/// A room's stored list entry (hot).
/// Per listed room.
enum StoredListEntryQuery {
    /// Binds the room.
    static let ofRoom: some HotQuery<RoomNid, ListEntryRow> = SyncModule.hotQuery(
        "SELECT section, sort_key, sidebar_order FROM room_list_entry WHERE room_nid = ?"
    )
}

/// Writes or replaces a room's list entry (hot).
/// Per moved room.
enum ListEntryUpsert {
    /// Room, section, repository order and sidebar order.
    static let row: some HotStatement<Parameters<RoomNid, ListSection, [UInt8], [UInt8]>> = SyncModule.hotStatement(
        """
        INSERT INTO room_list_entry (room_nid, section, sort_key, sidebar_order) VALUES (?, ?, ?, ?)
        ON CONFLICT (room_nid) DO UPDATE SET section = excluded.section, sort_key = excluded.sort_key, sidebar_order = excluded.sidebar_order
        """
    )
}

/// Deletes a room's list entry (hot).
/// Per removed room.
enum ListEntryDelete {
    /// Binds the room.
    static let row: some HotStatement<RoomNid> = SyncModule.hotStatement("DELETE FROM room_list_entry WHERE room_nid = ?")
}

/// What the list reads of a summary row.
struct ListSummaryRow: Sendable, SQLRowDecodable {
    /// The encoded tags.
    let tags: [UInt8]
    /// The activity key.
    let activity: ActivityKey
    /// The successor room.
    let successor: RoomNid?
    /// The summary's numeric, case-insensitive name key.
    let sidebarNameKey: [UInt8]

    /// Decodes `tags, bump_commit, bump_ts, successor_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        tags = try row.blob(0)
        activity = ActivityKey(commit: try row.int64(1), timestamp: try row.int64(2))
        successor = try SummaryColumns.optionalRoom(row, 3)
        sidebarNameKey = try row.blob(4)
    }
}

/// An invite as the list reads it.
struct ListInviteRow: Sendable, SQLRowDecodable {
    /// The inviter, when named.
    let inviter: UserNid?
    /// Whether the user dismissed this invite.
    let dismissal: InviteDismissalState

    /// Decodes `inviter_nid, dismissed`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        inviter = try SummaryColumns.optionalUser(row, 0)
        dismissal = try row.int64(1) == 0 ? .shown : .dismissed
    }
}

/// Whether the user dismissed an invite locally (`invite_dismissal` with the invite's digest, DC 9.2).
enum InviteDismissalState: Sendable, Equatable {
    /// Not dismissed.
    case shown
    /// Dismissed; it stays hidden until a different invite arrives.
    case dismissed
}

/// A stored list entry.
struct ListEntryRow: Sendable, Equatable, SQLRowDecodable {
    /// The section.
    let section: ListSection
    /// The sort key.
    let key: RoomSortKey
    /// The position in a paginated sidebar.
    let sidebarOrder: [UInt8]

    /// An entry from its parts.
    init(section: ListSection, key: RoomSortKey, sidebarOrder: [UInt8]? = nil) {
        self.section = section
        self.key = key
        self.sidebarOrder = sidebarOrder ?? key.bytes
    }

    /// Decodes `section, sort_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        section = try row.code(ListSection.self, 0)
        key = RoomSortKey(bytes: try row.blob(1))
        sidebarOrder = try row.blob(2)
    }
}

/// A room's stored user-tag rows, in name order (hot).
/// Per listed room.
enum StoredUserTagsQuery {
    /// Binds the room.
    static let ofRoom: some HotQuery<RoomNid, UserTagRow> = SyncModule.hotQuery(
        "SELECT tag_name, sort_key FROM room_user_tag WHERE room_nid = ? ORDER BY tag_name"
    )
}

/// Deletes a room's user-tag rows (hot).
/// Per room whose user tags changed.
enum UserTagDelete {
    /// Binds the room.
    static let ofRoom: some HotStatement<RoomNid> = SyncModule.hotStatement("DELETE FROM room_user_tag WHERE room_nid = ?")
}

/// Writes one user-tag row (hot).
/// Per room whose user tags changed.
enum UserTagInsert {
    /// Tag name, room, key.
    static let row: some HotStatement<Parameters<String, RoomNid, [UInt8]>> = SyncModule.hotStatement(
        "INSERT INTO room_user_tag (tag_name, room_nid, sort_key) VALUES (?, ?, ?)"
    )
}

/// One user tag of a listed room and the room's position under it (`room_user_tag`). Its name is compared by its
/// UTF-8 bytes, the order SQLite's `BINARY` collation gives `tag_name`.
struct UserTagRow: Sendable, Equatable, SQLRowDecodable {
    /// The tag's name in `m.tag`.
    let name: String
    /// The room's position under the tag.
    let key: TagOrderKey

    /// A row from its parts.
    init(name: String, key: TagOrderKey) {
        self.name = name
        self.key = key
    }

    /// Decodes `tag_name, sort_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        name = try row.text(0)
        key = TagOrderKey(bytes: try row.blob(1))
    }

    /// Rows are equal when their names have the same bytes, as the table's key compares them: two names Swift calls
    /// equal (canonically equivalent, such as a precomposed and a decomposed accent) are distinct tags in `m.tag`.
    static func == (lhs: UserTagRow, rhs: UserTagRow) -> Bool {
        lhs.name.utf8.elementsEqual(rhs.name.utf8) && lhs.key == rhs.key
    }
}
