internal import FabricCore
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
enum DocumentByEventQuery: StoreQuery {
    /// By event.
    case byEvent

    /// The event.
    typealias Bindings = EventNid
    /// The row.
    typealias Row = StoredDocument

    /// The SQL; `event_nid` is `UNIQUE`, so this seeks its index.
    var sql: StaticString { "SELECT doc_id, event_nid, room_nid, content_version, text, kind FROM search_doc WHERE event_nid = ?" }
    /// `search`.
    var module: SchemaModuleID { .search }
    /// Once per dirty event.
    var heat: StatementHeat { .hot }
}

/// Reads the document at one key.
enum DocumentByKeyQuery: StoreQuery {
    /// By key.
    case byKey

    /// The key.
    typealias Bindings = Int64
    /// The row.
    typealias Row = StoredDocument

    /// The SQL.
    var sql: StaticString { "SELECT doc_id, event_nid, room_nid, content_version, text, kind FROM search_doc WHERE doc_id = ?" }
    /// `search`.
    var module: SchemaModuleID { .search }
    /// Once per query candidate.
    var heat: StatementHeat { .hot }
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
enum PendingQuery: StoreQuery {
    /// By event.
    case byEvent

    /// The event.
    typealias Bindings = EventNid
    /// The row.
    typealias Row = StoredPending

    /// The SQL.
    var sql: StaticString { "SELECT event_nid, reason, attempts FROM search_pending WHERE event_nid = ?" }
    /// `search`.
    var module: SchemaModuleID { .search }
    /// Once per dirty event.
    var heat: StatementHeat { .hot }
}

/// Reads the rows the back-fill job drains: every reason but `awaitingPlaintext`, fewer than five failed attempts
/// (so one event that cannot be indexed never keeps the job busy), newest interned first.
enum DrainablePendingQuery: StoreQuery {
    /// At most `?` rows.
    case next

    /// The limit.
    typealias Bindings = Int64
    /// The rows.
    typealias Row = StoredPending

    /// The SQL.
    var sql: StaticString {
        "SELECT event_nid, reason, attempts FROM search_pending WHERE reason <> 2 AND attempts < 5 ORDER BY event_nid DESC LIMIT ?"
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Writes of `search_doc`.
enum DocumentWrite: StoreStatement {
    /// A new document.
    case insert
    /// Bindings of `insert`.
    typealias Bindings = Parameters<Int64, EventNid, RoomNid, [UInt8], SealedBlob, SearchDocumentKind>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO search_doc (doc_id, event_nid, room_nid, content_version, text, kind) VALUES (?, ?, ?, ?, ?, ?)"
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Rewrites a document in place, keeping its key (re-indexing reuses the key, DC 14.3).
enum DocumentUpdate: StoreStatement {
    /// By key.
    case byKey
    /// room, version, text, kind, key.
    typealias Bindings = Parameters<RoomNid, [UInt8], SealedBlob, SearchDocumentKind, Int64>

    /// The SQL.
    var sql: StaticString { "UPDATE search_doc SET room_nid = ?, content_version = ?, text = ?, kind = ? WHERE doc_id = ?" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Deletes one document row.
enum DocumentDelete: StoreStatement {
    /// By key.
    case byKey
    /// The key.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "DELETE FROM search_doc WHERE doc_id = ?" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Writes of the contentless FTS5 table.
enum IndexRowWrite: StoreStatement {
    /// Adds a document's tokens.
    case insert
    /// key, space-separated blind tokens.
    typealias Bindings = Parameters<Int64, String>

    /// The SQL.
    var sql: StaticString { "INSERT INTO search_fts (rowid, tokens) VALUES (?, ?)" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Deletes a document's tokens (`contentless_delete=1`).
enum IndexRowDelete: StoreStatement {
    /// By rowid.
    case byKey
    /// The key.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "DELETE FROM search_fts WHERE rowid = ?" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Writes of `search_pending`.
enum PendingWrite: StoreStatement {
    /// Inserts or re-reasons a row, keeping its attempt count.
    case upsert
    /// event, reason.
    typealias Bindings = Parameters<EventNid, SearchPendingReason>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO search_pending (event_nid, reason, attempts) VALUES (?1, ?2, 0)
        ON CONFLICT (event_nid) DO UPDATE SET reason = ?2
        """
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Deletes one pending row.
enum PendingDelete: StoreStatement {
    /// By event.
    case byEvent
    /// The event.
    typealias Bindings = EventNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM search_pending WHERE event_nid = ?" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Counts one more failed attempt of a pending row.
enum PendingAttempt: StoreStatement {
    /// By event.
    case byEvent
    /// The event.
    typealias Bindings = EventNid

    /// The SQL.
    var sql: StaticString { "UPDATE search_pending SET attempts = attempts + 1, reason = 3 WHERE event_nid = ?" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Whether a document key is taken.
enum KeyTakenQuery: StoreQuery {
    /// By key.
    case byKey

    /// The key.
    typealias Bindings = Int64
    /// The key, when taken.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT doc_id FROM search_doc WHERE doc_id = ?" }
    /// `search`.
    var module: SchemaModuleID { .search }
    /// Once per new document.
    var heat: StatementHeat { .hot }
}

/// The lowest free key directly above a taken key inside one millisecond (DC 14.3 tie counter).
enum FirstGapQuery: StoreQuery {
    /// Inside `[?1, ?2)`.
    case inMillisecond

    /// The millisecond's first key and its last key.
    typealias Bindings = Parameters<Int64, Int64>
    /// The free key.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT d.doc_id + 1 FROM search_doc AS d
        WHERE d.doc_id >= ?1 AND d.doc_id < ?2
          AND NOT EXISTS (SELECT 1 FROM search_doc AS n WHERE n.doc_id = d.doc_id + 1)
        ORDER BY d.doc_id LIMIT 1
        """
    }
    /// `search`.
    var module: SchemaModuleID { .search }
    /// Once per new document whose millisecond is taken.
    var heat: StatementHeat { .hot }
}
