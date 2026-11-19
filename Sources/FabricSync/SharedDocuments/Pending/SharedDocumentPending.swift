internal import FabricJSON
package import FabricStore
package import FabricWork

/// The local echo of in-flight shared-document edits, `shared_document_pending` (DC 3.4, 13.2, C50).
///
/// The row is written with the intent in the import transaction and overlaid on the synced copy by every
/// reader, so the settings UI shows the value being written at once, and a sync that delivers an older value
/// meanwhile does not clobber the user's edit on screen. Only rows whose intent is live count: a row whose
/// intent the engine failed (a rejection), the user cancelled, or that succeeded is ignored by readers and
/// deleted by the kind when it settles the intent or by the next edit of the same document.
///
/// ```swift
/// let topic = try SharedDocumentPending.overlaid(key, synced: .present(syncedContent), in: snapshot)
/// ```
package enum SharedDocumentPending {
    /// `sync.shared_document_pending.patch`, sealed under the intent ID.
    static let column = SealedColumn(module: .sync, table: "shared_document_pending", column: "patch")

    /// Records `edit` as the echo of `intent`, and forgets the rows of `edit`'s document whose intents are no
    /// longer live.
    static func insert(_ edit: KeyedDocumentEdit, intent: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        let document = Self.document(edit.key)
        let effect = Self.effect(of: edit.key)
        try txn.execute(PendingSettledDelete.ofDocument, document, effect: effect)
        let sealed = try txn.seal(edit.edit.jsonValue().encoded(), column: column, rowKey: intent.bytes)
        try txn.execute(PendingInsert.row, Parameters(intent.bytes, document, sealed), effect: effect)
    }

    /// Removes the echo of `intent` when the intent settles.
    static func remove(_ intent: IntentID, key: SharedDocumentKey, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(PendingDelete.ofIntent, intent.bytes, effect: Self.effect(of: key))
    }

    /// Whether the echo of `intent` is still stored. The kind deletes it only when it settles the intent, in the same
    /// transaction; a cancel or a dismissal deletes the intent alone. So an intent that is gone while its echo stays was
    /// withdrawn, and one gone with its echo was settled by its kind (a failure it settles keeps the failed row), which
    /// the window's follower reads as a success whose effect sync brings later (DC 13.2).
    package static func holdsEcho(of intent: IntentID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try !snapshot.query(PendingOfIntentQuery.byIntent, intent.bytes).isEmpty
    }

    /// The edits of `key`'s live intents, in lane order (the order the server will receive them).
    package static func edits<Store: SharedDocumentReading & ~Copyable>(for key: SharedDocumentKey, in store: borrowing Store)
        throws(StoreFailure) -> [SharedDocumentEdit]
    {
        try store.query(PendingQuery.liveOfDocument, Self.document(key)).map { row throws(StoreFailure) in
            let plaintext = try store.unseal(SealedBlob(bytes: row.patch), column: column, rowKey: row.intent)
            do {
                return try SharedDocumentEdit(json: try JSONDocument.parse(plaintext).root)
            } catch {
                throw .corruptRow(RowLocation(module: .sync, column: "shared_document_pending.patch", defect: .undecodableJSON))
            }
        }
    }

    /// The documents that have live edits, each once.
    package static func liveDocuments<Store: SharedDocumentReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> [SharedDocumentKey] {
        try store.query(PendingDocumentsQuery.live, NoBindings()).compactMap { text in
            guard let root = try? JSONDocument.parse(Array(text.utf8)).root else {
                return nil
            }
            return try? SharedDocumentKey(json: root)
        }
    }

    /// The document as the user will see it once the pending edits land: the synced copy with every live
    /// edit of `key` applied in lane order (DC 13.2).
    package static func overlaid<Store: SharedDocumentReading & ~Copyable>(
        _ key: SharedDocumentKey, synced: LatestDocument, in store: borrowing Store
    ) throws(StoreFailure) -> LatestDocument {
        SharedDocumentMerge.overlay(try edits(for: key, in: store), onto: synced)
    }

    /// The stored text of a document key.
    private static func document(_ key: SharedDocumentKey) -> String {
        String(decoding: key.jsonValue().encoded(), as: UTF8.self)
    }

    /// What a change to the echo of `key` marks: the input the document's readers watch.
    private static func effect(of key: SharedDocumentKey) -> StatementEffect {
        switch key {
        case .globalAccountData: .changes([.accountData: [.account]])
        case .roomAccountData(let room, _), .roomTags(let room): .changes([.accountData: [.room(room)]])
        case .state(let room, _, _): .changes([.roomState: [.room(room)]])
        case .pushRule: .changes([.pushRules: [.account]])
        }
    }
}

/// A transaction the pending echo can be read in: a reader snapshot, or the writer's transaction, which sees
/// its own writes (an import and its echo read back in one transaction).
package protocol SharedDocumentReading: ~Copyable {
    /// Runs a query.
    func query<S: StoreQuery>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) -> [S.Row]
    /// Opens a sealed value of one row.
    func unseal(_ blob: SealedBlob, column: SealedColumn, rowKey: [UInt8]) throws(StoreFailure) -> [UInt8]
}

/// Reader snapshots read the echo.
extension ReadTransaction: SharedDocumentReading {}

/// The writer's transaction reads the echo, its own writes included.
extension WriteTransaction: SharedDocumentReading {}

/// Inserts one echo row.
private enum PendingInsert: StoreStatement {
    /// One row.
    case row

    /// The intent ID, the document key text and the sealed patch.
    typealias Bindings = Parameters<[UInt8], String, SealedBlob>

    /// The SQL.
    var sql: StaticString { "INSERT INTO shared_document_pending (intent_id, doc_key, patch) VALUES (?1, ?2, ?3)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes the echo row of one intent.
private enum PendingDelete: StoreStatement {
    /// By intent.
    case ofIntent

    /// The intent ID.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "DELETE FROM shared_document_pending WHERE intent_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes the echo rows of one document whose intents are no longer live (failed by the engine, cancelled,
/// or settled by a build that left its row).
private enum PendingSettledDelete: StoreStatement {
    /// By document.
    case ofDocument

    /// The document key text.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString {
        """
        DELETE FROM shared_document_pending WHERE doc_key = ?1 AND NOT EXISTS (
          SELECT 1 FROM intent WHERE intent.intent_id = shared_document_pending.intent_id AND intent.state IN (1, 2, 3))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether one intent's echo row exists.
private enum PendingOfIntentQuery: StoreQuery {
    /// By intent.
    case byIntent

    /// The intent ID.
    typealias Bindings = [UInt8]
    /// A constant per row.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT 1 FROM shared_document_pending WHERE intent_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads the echo rows of live intents.
private enum PendingQuery: StoreQuery {
    /// The rows of one document whose intents are pending, awaiting observation or parked, in lane order.
    case liveOfDocument

    /// The document key text.
    typealias Bindings = String
    /// One row.
    typealias Row = PendingRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT p.intent_id, p.patch FROM shared_document_pending AS p JOIN intent AS i ON i.intent_id = p.intent_id
        WHERE p.doc_key = ?1 AND i.state IN (1, 2, 3) ORDER BY i.lane_seq, i.created_commit
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The documents with live edits.
private enum PendingDocumentsQuery: StoreQuery {
    /// Each document key text once, of the rows whose intents are pending, awaiting observation or parked.
    case live

    /// None.
    typealias Bindings = NoBindings
    /// The document key text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT DISTINCT p.doc_key FROM shared_document_pending AS p JOIN intent AS i ON i.intent_id = p.intent_id
        WHERE i.state IN (1, 2, 3)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One echo row.
private struct PendingRow: Sendable, SQLRowDecodable {
    /// The intent ID bytes, the row key of the sealed patch.
    let intent: [UInt8]
    /// The sealed patch.
    let patch: [UInt8]

    /// Decodes `intent_id, patch`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        intent = try row.blob(0)
        patch = try row.blob(1)
    }
}
