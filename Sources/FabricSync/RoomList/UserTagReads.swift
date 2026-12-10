package import FabricProtocol
package import FabricStore

/// The account's user tags and the rooms under one of them (DC 10.5, 10.6; `tags.md`), read from `room_user_tag`,
/// the index `RoomListOrder` keeps in the commit that writes a room's tags, so FabricPresentation's Tags filter
/// (`RoomListFilter.userTag`, W14.4) reads them inside its own snapshot like its other filters.
///
/// The tags are the distinct user tags (`TagMeaning.user`) of the listed rooms, ordered by display name, then by
/// name; names the spec says to ignore never appear. The rooms under a tag follow that tag's `order` (rooms with one
/// first, by order, then rooms without), then most recent activity, as favourites follow `m.favourite`'s; a row's
/// cursor is its position under the tag, so the next page starts after it. Both change only when a room's
/// `roomListOrder` mark is written, which is what a live query of them listens to.
///
/// ```swift
/// let tags = try UserTagReads.tags(in: snapshot)             // [UserTag], e.g. "personal", "work"
/// let rows = try UserTagReads.rooms(tagged: tags[0].name, probe: 61, in: snapshot)
/// ```
package enum UserTagReads {
    /// The distinct user tags of the listed rooms, by display name.
    package static func tags(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [UserTag] {
        let names = try snapshot.query(UserTagNamesQuery.all, NoBindings())
        let tags = names.compactMap { name -> UserTag? in
            guard case .user(let tag) = TagName(wireValue: name).meaning else {
                return nil
            }
            return tag
        }
        return tags.sorted { lhs, rhs in
            lhs.displayName == rhs.displayName ? lhs.name.wireValue < rhs.name.wireValue : lhs.displayName < rhs.displayName
        }
    }

    /// The first `probe` rows under `tag`, in the tag's order.
    package static func rooms(tagged tag: TagName, probe: Int64, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomListRow] {
        try snapshot.query(UserTagRoomsQuery.first, Parameters(tag.wireValue, probe))
    }

    /// The first rooms inside a space under this tag, in the tag's order.
    package static func rooms(tagged tag: TagName, inside space: RoomNid, probe: Int64, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [RoomListRow]
    {
        try snapshot.query(UserTagSpaceRoomsQuery.first, Parameters(tag.wireValue, space, probe))
    }

    /// The `probe` rows under `tag` after `cursor`, in the tag's order.
    package static func rooms(tagged tag: TagName, after cursor: RoomListCursor, probe: Int64, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> [RoomListRow]
    {
        try snapshot.query(UserTagRoomsAfterQuery.page, Parameters(tag.wireValue, cursor.sortKey, probe))
    }
}

/// A tag's position inside one space, restricted before the limit is applied.
enum UserTagSpaceRoomsQuery: StoreQuery {
    case first

    typealias Bindings = Parameters<String, RoomNid, Int64>
    typealias Row = RoomListRow

    var sql: StaticString {
        """
        SELECT r.room_id, e.section, t.sort_key, s.display_name, s.send_queue, s.health,
               u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind, e.sidebar_order
        FROM room_user_tag AS t
        JOIN room_list_entry AS e ON e.room_nid = t.room_nid
        JOIN room_ref AS r ON r.room_nid = t.room_nid
        JOIN room_summary AS s ON s.room_nid = t.room_nid
        LEFT JOIN room_unread AS u ON u.room_nid = t.room_nid AND u.thread = 1 AND u.root_nid = -1
        LEFT JOIN held_room AS h ON h.room_nid = t.room_nid
        WHERE t.tag_name = ?1 AND EXISTS (
          SELECT 1 FROM space_closure AS c WHERE c.space_nid = ?2 AND c.room_nid = t.room_nid)
        ORDER BY t.sort_key
        LIMIT ?3
        """
    }
    var module: SchemaModuleID { .sync }
    var heat: StatementHeat { .hot }
}

/// The distinct user-tag names (hot: the Filter menu reads them at frames that concern it).
enum UserTagNamesQuery: StoreQuery {
    /// Every name.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// One name.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT DISTINCT tag_name FROM room_user_tag ORDER BY tag_name" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per frame of the Filter menu.
    var heat: StatementHeat { .hot }
}

/// The first rows under one tag (hot).
enum UserTagRoomsQuery: StoreQuery {
    /// The page.
    case first

    /// The tag name and the probe limit.
    typealias Bindings = Parameters<String, Int64>
    /// One row; its cursor is the room's position under the tag.
    typealias Row = RoomListRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id, e.section, t.sort_key, s.display_name, s.send_queue, s.health,
               u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind, e.sidebar_order
        FROM room_user_tag AS t
        JOIN room_list_entry AS e ON e.room_nid = t.room_nid
        JOIN room_ref AS r ON r.room_nid = t.room_nid
        JOIN room_summary AS s ON s.room_nid = t.room_nid
        LEFT JOIN room_unread AS u ON u.room_nid = t.room_nid AND u.thread = 1 AND u.root_nid = -1
        LEFT JOIN held_room AS h ON h.room_nid = t.room_nid
        WHERE t.tag_name = ?1
        ORDER BY t.sort_key
        LIMIT ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// The list waits for it at every frame of the Tags filter.
    var heat: StatementHeat { .hot }
}

/// The rows under one tag after a position (hot).
enum UserTagRoomsAfterQuery: StoreQuery {
    /// The page.
    case page

    /// The tag name, the cursor's key and the probe limit.
    typealias Bindings = Parameters<String, [UInt8], Int64>
    /// One row; its cursor is the room's position under the tag.
    typealias Row = RoomListRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id, e.section, t.sort_key, s.display_name, s.send_queue, s.health,
               u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind, e.sidebar_order
        FROM room_user_tag AS t
        JOIN room_list_entry AS e ON e.room_nid = t.room_nid
        JOIN room_ref AS r ON r.room_nid = t.room_nid
        JOIN room_summary AS s ON s.room_nid = t.room_nid
        LEFT JOIN room_unread AS u ON u.room_nid = t.room_nid AND u.thread = 1 AND u.root_nid = -1
        LEFT JOIN held_room AS h ON h.room_nid = t.room_nid
        WHERE t.tag_name = ?1 AND t.sort_key > ?2
        ORDER BY t.sort_key
        LIMIT ?3
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Scrolling the Tags filter waits for it.
    var heat: StatementHeat { .hot }
}
