internal import FabricStore

/// One `search_doc` row.
struct StoredDocument: SQLRowDecodable, Sendable {
    /// The key used for newest-first paging.
    let key: SearchDocKey
    let event: EventNid
    /// The room it was indexed for.
    let room: RoomNid
    /// The content version indexed.
    let version: [UInt8]
    let hint: [UInt8]
    let legacy: Bool

    /// Decodes `doc_id, event_nid, room_nid, content_version, hint, legacy_kind`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = SearchDocKey(rawValue: try row.int64(0))
        do {
            event = try EventNid(try row.int64(1))
            room = try RoomNid(try row.int64(2))
        } catch {
            throw row.failure(1, .outOfRange)
        }
        version = try row.blob(3)
        hint = try row.blob(4)
        legacy = try row.int64(5) != 0
    }
}

/// Document keys, index rows and pending indexing work.
enum SearchTableSQL {
    /// Reads the document of one event.
    /// Once per dirty event.
    /// Binds the event.
    /// `event_nid` is `UNIQUE`, so this seeks its index.
    static let documentByEvent: some StoreQuery<EventNid, StoredDocument> = SearchModule.query(
        "SELECT doc_id, event_nid, room_nid, content_version, hint, legacy_kind FROM search_doc WHERE event_nid = ?"
    )

    static let nextUpgrade: some StoreQuery<Int64, StoredDocument> = SearchModule.query(
        "SELECT doc_id, event_nid, room_nid, content_version, hint, legacy_kind FROM search_doc WHERE legacy_kind <> 0 ORDER BY doc_id DESC LIMIT ?"
    )

    /// Reads the pending row of one event.
    /// Once per dirty event.
    static let pendingByEvent: some StoreQuery<EventNid, StoredPending> = SearchModule.query(
        "SELECT event_nid, reason, attempts FROM search_pending WHERE event_nid = ?"
    )

    /// Reads the rows the back-fill job drains: every reason but `awaitingPlaintext`, fewer than five failed attempts
    /// (so one event that cannot be indexed never keeps the job busy), newest interned first.
    /// At most `?` rows.
    /// Binds the limit.
    static let nextPending: some StoreQuery<Int64, StoredPending> = SearchModule.query(
        "SELECT event_nid, reason, attempts FROM search_pending WHERE reason <> 2 AND attempts < 5 ORDER BY event_nid DESC LIMIT ?"
    )

    /// Writes of `search_doc`.
    /// A new document.
    /// Bindings of `insert`.
    static let insertDocument: some StoreStatement<
        Parameters<Int64, EventNid, RoomNid, [UInt8], [UInt8]>
    > = SearchModule.statement(
        "INSERT INTO search_doc (doc_id, event_nid, room_nid, content_version, hint, legacy_kind) VALUES (?, ?, ?, ?, ?, 0)"
    )

    /// Rewrites a document in place, keeping its key (re-indexing reuses the key, DC 14.3).
    /// room, version, hint, key.
    static let updateDocument: some StoreStatement<Parameters<RoomNid, [UInt8], [UInt8], Int64>> = SearchModule.statement(
        "UPDATE search_doc SET room_nid = ?, content_version = ?, hint = ?, legacy_kind = 0 WHERE doc_id = ?"
    )

    /// Deletes one document row.
    /// Binds the key.
    static let deleteDocument: some StoreStatement<Int64> = SearchModule.statement("DELETE FROM search_doc WHERE doc_id = ?")

    static let upsertPending: some StoreStatement<Parameters<EventNid, SearchPendingReason>> = SearchModule.statement(
        """
        INSERT INTO search_pending (event_nid, reason, attempts) VALUES (?1, ?2, 0)
        ON CONFLICT (event_nid) DO UPDATE SET reason = ?2
        """
    )

    /// Deletes one pending row.
    static let deletePending: some StoreStatement<EventNid> = SearchModule.statement("DELETE FROM search_pending WHERE event_nid = ?")

    /// Counts one more failed attempt of a pending row.
    static let recordAttempt: some StoreStatement<EventNid> = SearchModule.statement(
        "UPDATE search_pending SET attempts = attempts + 1, reason = 3 WHERE event_nid = ?"
    )

    /// Whether a document key is taken.
    /// Once per new document.
    /// Binds the key.
    /// The key, when taken.
    static let keyTaken: some StoreQuery<Int64, Int64> = SearchModule.query("SELECT doc_id FROM search_doc WHERE doc_id = ?")

    /// The lowest free key directly above a taken key inside one millisecond (DC 14.3 tie counter).
    /// Once per new document whose millisecond is taken.
    /// Inside `[?1, ?2)`.
    /// Binds the millisecond's first key and its last key.
    static let firstGap: some StoreQuery<Parameters<Int64, Int64>, Int64> = SearchModule.query(
        """
        SELECT d.doc_id + 1 FROM search_doc AS d
        WHERE d.doc_id >= ?1 AND d.doc_id < ?2
          AND NOT EXISTS (SELECT 1 FROM search_doc AS n WHERE n.doc_id = d.doc_id + 1)
        ORDER BY d.doc_id LIMIT 1
        """
    )
}

/// One `search_pending` row.
struct StoredPending: SQLRowDecodable, Sendable {
    let event: EventNid
    /// Why it is not indexed yet.
    let reason: SearchPendingReason
    /// Indexing attempts so far.
    let attempts: Int64

    /// Decodes `event_nid, reason, attempts`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            event = try EventNid(try row.int64(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        reason = try row.code(SearchPendingReason.self, 1)
        attempts = try row.int64(2)
    }
}
