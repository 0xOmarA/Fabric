internal import FabricStore

/// People, rooms and spaces for directory resolution.
enum DirectoryResolverSQL {
    /// The people directory in the order of its display names, for an empty From popover.
    /// The first rows.
    /// Binds the most rows.
    /// A scan of the directory's content with a sort, run once per popover opening.
    static let alphabeticalPeople: some StoreQuery<Int64, PeopleRow> = SearchModule.query(
        "SELECT user_id, display_name FROM people_word ORDER BY display_name, user_id LIMIT ?"
    )

    /// Every room directory row, for an empty In popover.
    /// The first rows.
    /// Binds the most rows.
    /// A scan of the directory's content, run once per popover opening.
    static let allRooms: some StoreQuery<Int64, RoomDirectoryRowRead> = SearchModule.query(
        "SELECT rowid, name, alias, members FROM room_directory_word LIMIT ?"
    )

    /// One room's directory row.
    /// Once per resolved conversation.
    /// Binds the room.
    static let roomEntry: some HotQuery<RoomNid, RoomDirectoryRowRead> = SearchModule.hotQuery(
        "SELECT rowid, name, alias, members FROM room_directory_word WHERE rowid = ?"
    )

    /// The display name a user has in any room this store holds, named ones first; a row exists when the store knows the
    /// user from any room, left ones included.
    /// Once per resolved user ID.
    /// Binds the user.
    /// The name, empty when the user has none.
    /// Over `room_member_by_user`.
    static let knownName: some HotQuery<UserNid, String> = SyncModule.hotQuery(
        "SELECT coalesce(display_name, '') FROM room_member WHERE user_nid = ? ORDER BY display_name IS NULL LIMIT 1"
    )

    /// The direct conversations the account is joined to or invited to in which a user is joined or invited.
    /// Once per resolved `in:@person`.
    /// Binds the user.
    /// Over `room_member_by_user`.
    static let directRooms: some HotQuery<UserNid, RoomNid> = SyncModule.hotQuery(
        """
        SELECT m.room_nid FROM room_member AS m
        JOIN room_summary AS s ON s.room_nid = m.room_nid
        JOIN room_meta AS r ON r.room_nid = m.room_nid
        WHERE m.user_nid = ? AND m.membership IN (1, 2) AND s.directness = 2 AND r.own_membership IN (1, 2)
        """
    )

    /// Whether a room is a space (`RoomKind.space`).
    /// Once per resolved conversation name.
    /// Binds the room.
    /// The `RoomKind` code.
    static let roomKind: some HotQuery<RoomNid, Int64> = SyncModule.hotQuery("SELECT kind FROM room_summary WHERE room_nid = ?")

    /// The joined conversations of a space and its subspaces (`space_closure`), the subspaces themselves left out.
    /// Binds the space.
    static let spaceConversations: some StoreQuery<RoomNid, RoomNid> = SyncModule.query(
        """
        SELECT c.room_nid FROM space_closure AS c
        JOIN room_meta AS r ON r.room_nid = c.room_nid
        LEFT JOIN room_summary AS s ON s.room_nid = c.room_nid
        WHERE c.space_nid = ? AND c.room_nid <> c.space_nid AND r.own_membership = 1 AND coalesce(s.kind, 1) <> 2
        """
    )

    /// The rooms a user is joined or invited in.
    /// Once per person a limited caller is offered.
    /// Binds the user.
    /// Over `room_member_by_user`.
    static let memberRooms: some HotQuery<UserNid, RoomNid> = SyncModule.hotQuery(
        "SELECT room_nid FROM room_member WHERE user_nid = ? AND membership IN (1, 2)"
    )
}
