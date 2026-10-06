internal import FabricCore
internal import FabricStore

/// The rebuild of the room and people directories (DC 14.6, 14.8) after `SQLITE_CORRUPT_VTAB` from one of their
/// four FTS5 tables (D15).
///
/// The directories are derived from room state and members, so nothing is fetched. One transaction repairs the
/// tables and empties them; the `searchIndex` job then recomputes the room rows in chunks of `roomsPerChunk`
/// rooms and leaves a people mark per joined room, which refreshes that room's members in chunks too. Until it
/// finishes, room and people search return fewer results; the message index is untouched.
enum DirectoryRebuild {
    /// Rooms whose directory row one job chunk recomputes.
    static let roomsPerChunk = 200

    /// Repairs and empties the four directory tables, then queues the recomputation of every row.
    ///
    /// These are FTS5 tables with content, where `'delete-all'` is refused (it exists only for contentless and
    /// external-content tables), so `'rebuild'` first rewrites each table's index from its own content rows,
    /// which a flipped byte in the index does not reach; once the index is whole, deleting every row works.
    /// Rows recomputed from room state replace the old ones, because the rows the damaged transactions could not
    /// write are stale.
    static func rebuildAll(in txn: inout WriteTransaction) throws(StoreFailure) {
        for table in DirectoryTableRepair.allCases {
            try txn.execute(table, NoBindings(), effect: .bookkeeping)
        }
        for table in DirectoryTableClear.allCases {
            try txn.execute(table, NoBindings(), effect: .bookkeeping)
        }
        try SearchIndexJob.markDirectoryRooms(after: nil, in: &txn)
    }

    /// Recomputes the room rows of the next `roomsPerChunk` known rooms after `after`, leaving a people mark for
    /// each joined one; returns the last room done when more may remain, nil when every room is done.
    static func chunk(after: RoomNid?, in txn: inout WriteTransaction) throws(StoreFailure) -> RoomNid? {
        let page = try txn.query(KnownRoomPageQuery.page, Parameters(after?.value ?? 0, Int64(roomsPerChunk)))
        for room in page {
            try RoomDirectory.refresh(room, in: &txn)
            if try txn.query(OwnMembershipQuery.ofRoom, room).first.flatMap(OwnMembership.init(rawValue:)) == .joined {
                try SearchIndexJob.markRoomPeople(room, in: &txn)
            }
        }
        return page.count == roomsPerChunk ? page.last : nil
    }
}

/// FTS5's `'rebuild'` on each directory table: rewrites the full-text index from the table's content rows.
enum DirectoryTableRepair: StoreStatement, CaseIterable {
    /// `room_directory_tri`.
    case roomTrigram
    /// `room_directory_word`.
    case roomWord
    /// `people_tri`.
    case peopleTrigram
    /// `people_word`.
    case peopleWord

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .roomTrigram: "INSERT INTO room_directory_tri (room_directory_tri) VALUES ('rebuild')"
        case .roomWord: "INSERT INTO room_directory_word (room_directory_word) VALUES ('rebuild')"
        case .peopleTrigram: "INSERT INTO people_tri (people_tri) VALUES ('rebuild')"
        case .peopleWord: "INSERT INTO people_word (people_word) VALUES ('rebuild')"
        }
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Deletes every row of each directory table.
enum DirectoryTableClear: StoreStatement, CaseIterable {
    /// `room_directory_tri`.
    case roomTrigram
    /// `room_directory_word`.
    case roomWord
    /// `people_tri`.
    case peopleTrigram
    /// `people_word`.
    case peopleWord

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .roomTrigram: "DELETE FROM room_directory_tri"
        case .roomWord: "DELETE FROM room_directory_word"
        case .peopleTrigram: "DELETE FROM people_tri"
        case .peopleWord: "DELETE FROM people_word"
        }
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Reads the next known rooms by integer.
enum KnownRoomPageQuery: StoreQuery {
    /// One page.
    case page

    /// The integer to continue after, the page size.
    typealias Bindings = Parameters<Int64, Int64>
    /// The rooms.
    typealias Row = RoomNid

    /// The SQL; `room_nid` is the primary key.
    var sql: StaticString { "SELECT room_nid FROM room_meta WHERE room_nid > ? ORDER BY room_nid LIMIT ?" }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}
