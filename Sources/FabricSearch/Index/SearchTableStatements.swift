internal import FabricStore

/// One `search_doc` row.
struct StoredDocument: SQLRowDecodable, Sendable {
    /// The document key (FTS5 rowid).
    let key: SearchDocKey
    /// The event.
    let event: EventNid
    /// The room it was indexed for.
    let room: RoomNid
    /// The content version indexed.
    let version: [UInt8]
    /// The sealed effective plain text; empty for an unindexable event.
    let text: SealedBlob
    /// What the event is, for the query's visibility rules (an `m.server_notice` message is hidden outside the
    /// server-notices room, DC 14.2).
    let kind: SearchDocumentKind

    /// Decodes `doc_id, event_nid, room_nid, content_version, text, kind`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = SearchDocKey(rawValue: try row.int64(0))
        do {
            event = try EventNid(try row.int64(1))
            room = try RoomNid(try row.int64(2))
        } catch {
            throw row.failure(1, .outOfRange)
        }
        version = try row.blob(3)
        text = try row.sealed(4)
        kind = try row.code(SearchDocumentKind.self, 5)
    }
}

/// Reads the document of one event.
/// Once per dirty event.
enum DocumentByEventQuery {
    /// Binds the event.
    /// `event_nid` is `UNIQUE`, so this seeks its index.
    static let byEvent: some HotQuery<EventNid, StoredDocument> = SearchModule.hotQuery(
        "SELECT doc_id, event_nid, room_nid, content_version, text, kind FROM search_doc WHERE event_nid = ?"
    )
}

/// Reads the document at one key.
/// Once per query candidate.
enum DocumentByKeyQuery {
    /// Binds the key.
    static let byKey: some HotQuery<Int64, StoredDocument> = SearchModule.hotQuery(
        "SELECT doc_id, event_nid, room_nid, content_version, text, kind FROM search_doc WHERE doc_id = ?"
    )
}

/// One `search_pending` row.
struct StoredPending: SQLRowDecodable, Sendable {
    /// The event.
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

/// Reads the pending row of one event.
/// Once per dirty event.
enum PendingQuery {
    /// Binds the event.
    static let byEvent: some HotQuery<EventNid, StoredPending> = SearchModule.hotQuery(
        "SELECT event_nid, reason, attempts FROM search_pending WHERE event_nid = ?"
    )
}

/// Reads the rows the back-fill job drains: every reason but `awaitingPlaintext`, fewer than five failed attempts
/// (so one event that cannot be indexed never keeps the job busy), newest interned first.
enum DrainablePendingQuery {
    /// At most `?` rows.
    /// Binds the limit.
    static let next: some StoreQuery<Int64, StoredPending> = SearchModule.query(
        "SELECT event_nid, reason, attempts FROM search_pending WHERE reason <> 2 AND attempts < 5 ORDER BY event_nid DESC LIMIT ?"
    )
}

/// Writes of `search_doc`.
enum DocumentWrite {
    /// A new document.
    /// Bindings of `insert`.
    static let insert: some StoreStatement<
        Parameters<Int64, EventNid, RoomNid, [UInt8], SealedBlob, SearchDocumentKind>
    > = SearchModule.statement(
        "INSERT INTO search_doc (doc_id, event_nid, room_nid, content_version, text, kind) VALUES (?, ?, ?, ?, ?, ?)"
    )
}

/// Rewrites a document in place, keeping its key (re-indexing reuses the key, DC 14.3).
enum DocumentUpdate {
    /// room, version, text, kind, key.
    static let byKey: some StoreStatement<Parameters<RoomNid, [UInt8], SealedBlob, SearchDocumentKind, Int64>> = SearchModule.statement(
        "UPDATE search_doc SET room_nid = ?, content_version = ?, text = ?, kind = ? WHERE doc_id = ?"
    )
}

/// Deletes one document row.
enum DocumentDelete {
    /// Binds the key.
    static let byKey: some StoreStatement<Int64> = SearchModule.statement("DELETE FROM search_doc WHERE doc_id = ?")
}

/// Writes of the contentless FTS5 table.
enum IndexRowWrite {
    /// Adds a document's tokens.
    /// key, space-separated blind tokens.
    static let insert: some StoreStatement<Parameters<Int64, String>> = SearchModule.statement(
        "INSERT INTO search_fts (rowid, tokens) VALUES (?, ?)"
    )
}

/// Deletes a document's tokens (`contentless_delete=1`).
enum IndexRowDelete {
    /// Binds the key.
    static let byKey: some StoreStatement<Int64> = SearchModule.statement("DELETE FROM search_fts WHERE rowid = ?")
}

/// Writes of `search_pending`.
enum PendingWrite {
    /// Inserts or re-reasons a row, keeping its attempt count.
    /// event, reason.
    static let upsert: some StoreStatement<Parameters<EventNid, SearchPendingReason>> = SearchModule.statement(
        """
        INSERT INTO search_pending (event_nid, reason, attempts) VALUES (?1, ?2, 0)
        ON CONFLICT (event_nid) DO UPDATE SET reason = ?2
        """
    )
}

/// Deletes one pending row.
enum PendingDelete {
    /// Binds the event.
    static let byEvent: some StoreStatement<EventNid> = SearchModule.statement("DELETE FROM search_pending WHERE event_nid = ?")
}

/// Counts one more failed attempt of a pending row.
enum PendingAttempt {
    /// Binds the event.
    static let byEvent: some StoreStatement<EventNid> = SearchModule.statement(
        "UPDATE search_pending SET attempts = attempts + 1, reason = 3 WHERE event_nid = ?"
    )
}

/// Whether a document key is taken.
/// Once per new document.
enum KeyTakenQuery {
    /// Binds the key.
    /// The key, when taken.
    static let byKey: some HotQuery<Int64, Int64> = SearchModule.hotQuery("SELECT doc_id FROM search_doc WHERE doc_id = ?")
}

/// The lowest free key directly above a taken key inside one millisecond (DC 14.3 tie counter).
/// Once per new document whose millisecond is taken.
enum FirstGapQuery {
    /// Inside `[?1, ?2)`.
    /// Binds the millisecond's first key and its last key.
    static let inMillisecond: some HotQuery<Parameters<Int64, Int64>, Int64> = SearchModule.hotQuery(
        """
        SELECT d.doc_id + 1 FROM search_doc AS d
        WHERE d.doc_id >= ?1 AND d.doc_id < ?2
          AND NOT EXISTS (SELECT 1 FROM search_doc AS n WHERE n.doc_id = d.doc_id + 1)
        ORDER BY d.doc_id LIMIT 1
        """
    )
}
