internal import FabricCore
internal import FabricStore

/// The writer's statements on the search file (`SearchFileModule`, search engine options 4.3, 4.4). They name the
/// file's tables without a schema, so the same text runs on the file's own connection and on a connection that
/// attaches it.

/// What the writer reads of one stored record.
struct StoredRecordRow: SQLRowDecodable, Sendable {
    /// `doc_id`.
    let key: SearchDocKey
    /// `content_version`.
    let contentVersion: [UInt8]
    /// `kinds`.
    let kinds: SearchMessageKinds
    /// `analysis`.
    let analysis: Int64

    /// Decodes `doc_id, content_version, kinds, analysis`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = SearchDocKey(rawValue: try row.int64(0))
        contentVersion = try row.blob(1)
        kinds = SearchMessageKinds(rawValue: try row.int64(2))
        analysis = try row.int64(3)
    }
}

enum SearchFileSQL {
    /// Reads one record by its event.
    /// Once per written message.
    /// By `event_id`.
    /// Binds the event.
    /// The record's key and version.
    static let recordByEvent: some HotQuery<EventId, StoredRecordRow> = SearchFileModule.hotQuery(
        "SELECT doc_id, content_version, kinds, analysis FROM search_record WHERE event_id = ?"
    )

    /// The keys of one conversation's records, a chunk at a time, for removing a conversation (left, forgotten).
    /// Once per removed chunk.
    /// Up to `limit` keys of the room.
    /// Binds the room and the limit.
    static let roomKeys: some HotQuery<Parameters<RoomId, Int64>, Int64> = SearchFileModule.hotQuery(
        "SELECT doc_id FROM search_record WHERE room_id = ? ORDER BY doc_id LIMIT ?"
    )

    /// Reads one `search_meta` integer (the column is `ANY`: integers for counters and commits, bytes otherwise).
    /// Binds the key's raw value.
    static let metaInteger: some StoreQuery<String, Int64> = SearchFileModule.query("SELECT value FROM search_meta WHERE key = ?")

    /// Every `move_conversation` row.
    static let moveRows: some StoreQuery<NoBindings, MoveRow> = SearchFileModule.query(
        "SELECT room_id, below_event, to_move, moved, done FROM move_conversation"
    )

    /// Raises the file's move batch number by one (`search_meta.moveBatch`), the mark a checkpoint makes durable for the
    /// store's mirror of "moved".
    /// The raise.
    static let raiseBatchCount: some StoreStatement<NoBindings> = SearchFileModule.statement(
        """
        INSERT INTO search_meta (key, value) VALUES ('moveBatch', 1)
        ON CONFLICT (key) DO UPDATE SET value = value + 1
        """
    )

    static let putRecord: some HotStatement<Parameters<Int64, EventId, RoomId, UserId, EventId?, Int64, [UInt8], String, Int64>> =
        SearchFileModule.hotStatement(
            """
            INSERT INTO search_record (doc_id, event_id, room_id, sender_id, thread_root_id, kinds, content_version, text, analysis)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT (event_id) DO UPDATE SET room_id = excluded.room_id, sender_id = excluded.sender_id,
              thread_root_id = excluded.thread_root_id, kinds = excluded.kinds, content_version = excluded.content_version,
              text = excluded.text, analysis = excluded.analysis
            """)

    static let deleteRecord: some HotStatement<Int64> = SearchFileModule.hotStatement("DELETE FROM search_record WHERE doc_id = ?")
    static let keyTaken: some HotQuery<Int64, Int64> = SearchFileModule.hotQuery("SELECT 1 FROM search_record WHERE doc_id = ?")
    static let firstGap: some HotQuery<Parameters<Int64, Int64>, Int64> = SearchFileModule.hotQuery(
        """
        SELECT r.doc_id + 1 FROM search_record AS r
        WHERE r.doc_id BETWEEN ?1 AND ?2 - 1
          AND NOT EXISTS (SELECT 1 FROM search_record AS n WHERE n.doc_id = r.doc_id + 1)
        ORDER BY r.doc_id LIMIT 1
        """)

    static let insertTokens: some HotStatement<Parameters<Int64, String, String>> = SearchFileModule.hotStatement(
        "INSERT INTO search_text (rowid, t, f) VALUES (?, ?, ?)")
    static let deleteTokens: some HotStatement<Int64> = SearchFileModule.hotStatement("DELETE FROM search_text WHERE rowid = ?")
    static let setMeta: some StoreStatement<Parameters<String, Int64>> = SearchFileModule.statement(
        "INSERT INTO search_meta (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value")

    // Existing files have non-null columns for opening history. They never contained
    // more than the one most recent opening available in room_opened.
    static let recordSend: some StoreStatement<Parameters<RoomId, Int64>> = SearchFileModule.statement(
        """
        INSERT INTO use_conversation (room_id, last_sent_ms, openings, opened_days) VALUES (?1, ?2, x'', x'')
        ON CONFLICT (room_id) DO UPDATE SET last_sent_ms = max(coalesce(last_sent_ms, ?2), ?2)
        """)

    static let start: some StoreStatement<Parameters<RoomId, Int64, Int64>> = SearchFileModule.statement(
        """
        INSERT INTO move_conversation (room_id, below_event, to_move, moved, done) VALUES (?, ?, ?, 0, 0)
        ON CONFLICT (room_id) DO NOTHING
        """)
    static let advance: some StoreStatement<Parameters<Int64?, Int64, Int64, RoomId>> = SearchFileModule.statement(
        """
        UPDATE move_conversation SET below_event = ?1, moved = moved + ?2,
          done = CASE WHEN ?3 = 1 THEN (SELECT value FROM search_meta WHERE key = 'moveBatch') ELSE done END
        WHERE room_id = ?4
        """)
}

/// One `move_conversation` row as read.
struct MoveRow: SQLRowDecodable, Sendable {
    let room: RoomId
    let entry: SearchFileMoveRow

    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            room = try RoomId(try row.text(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        entry = try SearchFileMoveRow(
            below: row.optionalInt64(1), toMove: row.int64(2), moved: row.int64(3), done: row.int64(4))
    }
}
