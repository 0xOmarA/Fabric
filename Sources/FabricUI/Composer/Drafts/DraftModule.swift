package import FabricCore
package import FabricStore

/// The composer's schema module of `ui.sqlite` (ES 1.8.14): one sealed draft per account, room and thread.
///
/// `ui.sqlite` is crash-safe with `CorruptionPolicy.recreate` (backbone 2.4): a draft is convenience, never primary
/// data, so a damaged file is renamed aside (Settings → Storage can still recover its drafts) and a new one starts
/// empty. Like every non-fenced database it evolves additively (backbone 3.8). The file's other modules (scroll
/// anchors, selection) belong to their own owners; the app's composition root opens the file once with all of them,
/// and `SchemaModuleSet.uiDrafts` is the set of this module alone, for the composer's tests.
///
/// Version 2 adds `draft_sent`: before a send is submitted, the draft holds the text being sent and this row the send's
/// transaction ID with the draft's sealed document as it was then, in one transaction (`DraftStore.markSending`). The
/// draft is deleted once the inbox recorded the send; a kill or a power cut between that record (power-safe) and the
/// deletion (in this crash-safe file) leaves both rows, and the next restore asks whether the account recorded that
/// transaction and drops the draft when it did, so the text never comes back to be sent twice. Every other write of the
/// draft deletes the row, and a build of version 1, which never reads or writes it, changes the draft's sealed bytes
/// with any save, so the row counts only while the draft still holds exactly what was being sent.
///
/// Version 3 adds `draft.saved_at`, when the draft was last saved, which the Drafts & sent page lists drafts by; a draft
/// an older build saved keeps 0 or its last time.
nonisolated package enum DraftModule: SchemaModule {
    /// `uiDraft`.
    package static let id = SchemaModuleID.uiDraft
    /// Version 3: version 2 with `draft.saved_at`.
    package static let currentVersion = SchemaVersion.third
    /// Every build reads version 2: an older build never queries `draft_sent`.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 2: an older build's save changes the draft's sealed bytes, so a `draft_sent` row it
    /// leaves behind no longer matches the draft and is never taken as its send.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The table of ES 1.8.14.
    package static let creation: [StaticString] = [
        """
        CREATE TABLE draft (
          account     BLOB    NOT NULL,      -- AccountKey
          room_id     TEXT    NOT NULL,
          thread      TEXT    NOT NULL,      -- ThreadSelection encoding: `main` or `thread:<root event ID>`
          document    BLOB    NOT NULL,      -- sealed HTML of the RichDocument, pills as matrix.to links (<= 256 KiB)
          PRIMARY KEY (account, room_id, thread)
        ) STRICT, WITHOUT ROWID
        """
    ] + versionTwo + versionThree
    /// Version 1 to 2: `draft_sent`, created empty (schema only); 2 to 3: `saved_at`, 0 in the drafts that exist.
    package static let steps: [MigrationStep] = [
        MigrationStep(from: .first, statements: versionTwo, followUp: .schemaOnly),
        MigrationStep(from: .second, statements: versionThree, followUp: .schemaOnly),
    ]
    /// What version 3 adds: when each draft was last saved, in Unix milliseconds.
    package static let versionThree: [StaticString] = [
        "ALTER TABLE draft ADD COLUMN saved_at INTEGER NOT NULL DEFAULT 0"
    ]
    /// What version 2 adds: `draft_sent`, one row per draft whose text was handed to a send, with the send's transaction
    /// and the draft's sealed document as it was then, byte for byte. A `[StaticString]` list literal so lint L11 and the
    /// statement-plan scan read it as creation DDL.
    package static let versionTwo: [StaticString] = [
        """
        CREATE TABLE draft_sent (
          account   BLOB  NOT NULL,      -- AccountKey, as draft.account
          room_id   TEXT  NOT NULL,
          thread    TEXT  NOT NULL,      -- as draft.thread
          txn_id    TEXT  NOT NULL,      -- the send's TransactionId
          document  BLOB  NOT NULL,      -- draft.document when the send began (sealed bytes, compared, never opened)
          PRIMARY KEY (account, room_id, thread)
        ) STRICT, WITHOUT ROWID
        """
    ]

    /// The sealed column.
    static let documentColumn = SealedColumn(module: .uiDraft, table: "draft", column: "document")
}

/// The draft module's identifier, declared with the module.
extension SchemaModuleID {
    /// The composer's drafts in `ui.sqlite` (ES 1.8.14).
    nonisolated package static let uiDraft = SchemaModuleID("uiDraft")
}

/// The draft module alone, declared with the module.
extension SchemaModuleSet {
    /// `ui.sqlite` with only the drafts module, as the composer's tests open it.
    nonisolated package static var uiDrafts: SchemaModuleSet {
        get throws(SchemaModuleSetError) {
            try SchemaModuleSet([DraftModule.self])
        }
    }
}

/// Writes of `draft`.
nonisolated enum DraftStatement: StoreStatement {
    /// Inserts or replaces one draft.
    case upsert
    /// Deletes one draft.
    case delete

    /// Account, room, thread and (for `upsert`) the sealed document and the save's time; `delete` binds the first three.
    typealias Bindings = DraftBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .upsert:
            "INSERT INTO draft (account, room_id, thread, document, saved_at) VALUES (?, ?, ?, ?, ?) ON CONFLICT (account, room_id, thread) DO UPDATE SET document = excluded.document, saved_at = excluded.saved_at"
        case .delete: "DELETE FROM draft WHERE account = ? AND room_id = ? AND thread = ?"
        }
    }

    /// `uiDraft`.
    var module: SchemaModuleID { .uiDraft }
}

/// Writes of `draft_sent`.
nonisolated enum DraftSentStatement: StoreStatement {
    /// Records the send of one draft.
    case upsert
    /// Forgets the send of one draft.
    case delete

    /// Account, room, thread and (for `upsert`) the transaction and the sealed document.
    typealias Bindings = DraftSentBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .upsert:
            "INSERT INTO draft_sent (account, room_id, thread, txn_id, document) VALUES (?, ?, ?, ?, ?) ON CONFLICT (account, room_id, thread) DO UPDATE SET txn_id = excluded.txn_id, document = excluded.document"
        case .delete: "DELETE FROM draft_sent WHERE account = ? AND room_id = ? AND thread = ?"
        }
    }

    /// `uiDraft`.
    var module: SchemaModuleID { .uiDraft }
}

/// Reads of `draft_sent`.
nonisolated enum DraftSentQuery: StoreQuery {
    /// The recorded send of one draft.
    case send

    /// Account, room and thread.
    typealias Bindings = DraftSentBindings
    /// The transaction and the sealed document.
    typealias Row = DraftSentRow

    /// The SQL.
    var sql: StaticString { "SELECT txn_id, document FROM draft_sent WHERE account = ? AND room_id = ? AND thread = ?" }
    /// `uiDraft`.
    var module: SchemaModuleID { .uiDraft }
}

/// The parameters of a `draft_sent` statement: the row's key and, for writes, the send.
nonisolated struct DraftSentBindings: SQLBindable {
    /// The row key's three columns.
    let key: DraftRowKey
    /// The transaction and the sealed document, bound after the key when present.
    let send: DraftSentBinding

    /// Binds the key columns, then the send when there is one.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try key.account.bind(to: &cursor)
        try key.room.bind(to: &cursor)
        try key.thread.bind(to: &cursor)
        switch send {
        case .sent(let transaction, let document):
            try transaction.rawValue.bind(to: &cursor)
            try document.bind(to: &cursor)
        case .none: break
        }
    }
}

/// Whether a statement binds a send.
nonisolated enum DraftSentBinding: Sendable {
    /// The key only.
    case none
    /// The key, this transaction and this sealed document.
    case sent(TransactionId, SealedBlob)
}

/// One read `draft_sent` row.
nonisolated struct DraftSentRow: SQLRowDecodable, Sendable {
    /// The transaction ID as stored.
    let transaction: String
    /// The sealed document as it was when the send began.
    let document: SealedBlob

    /// Columns 0 and 1.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        transaction = try row.text(0)
        document = try row.sealed(1)
    }
}

/// Reads of `draft`.
nonisolated enum DraftQuery: StoreQuery {
    /// The sealed document of one draft.
    case document

    /// Account, room and thread.
    typealias Bindings = DraftBindings
    /// The sealed document.
    typealias Row = DraftRow

    /// The SQL.
    var sql: StaticString { "SELECT document FROM draft WHERE account = ? AND room_id = ? AND thread = ?" }
    /// `uiDraft`.
    var module: SchemaModuleID { .uiDraft }
}

/// The parameters of a draft statement: the row's key and, for writes, its sealed document.
nonisolated struct DraftBindings: SQLBindable {
    /// The row key's three columns.
    let key: DraftRowKey
    /// The sealed document, bound after the key when present.
    let document: DraftDocumentBinding

    /// Binds the key columns, then the document when there is one.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try key.account.bind(to: &cursor)
        try key.room.bind(to: &cursor)
        try key.thread.bind(to: &cursor)
        switch document {
        case .sealed(let blob, let savedAt):
            try blob.bind(to: &cursor)
            try savedAt.bind(to: &cursor)
        case .none: break
        }
    }
}

/// Whether a statement binds a sealed document.
nonisolated enum DraftDocumentBinding: Sendable {
    /// The key only.
    case none
    /// The key, this document and when it was saved, in Unix milliseconds.
    case sealed(SealedBlob, savedAt: Int64)
}

/// The three key columns of a draft row as stored.
nonisolated struct DraftRowKey: Sendable, Hashable {
    /// `account`: the account key's bytes.
    let account: [UInt8]
    /// `room_id`.
    let room: String
    /// `thread`: `main` or `thread:<root event ID>`.
    let thread: String

    /// The sealing row key: the three columns joined by NUL, so a sealed draft opens only in its own row.
    var sealingKey: [UInt8] {
        account + [0] + Array(room.utf8) + [0] + Array(thread.utf8)
    }
}

/// One read draft row: its sealed document.
nonisolated struct DraftRow: SQLRowDecodable, Sendable {
    /// The sealed document.
    let document: SealedBlob

    /// The blob of column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        document = try row.sealed(0)
    }
}

/// Deletes every draft of one account.
nonisolated enum DraftAccountStatement: StoreStatement {
    /// Deletes the account's drafts.
    case deleteAll
    /// Deletes the account's records of sends.
    case deleteSends

    /// The account key's bytes.
    typealias Bindings = DraftAccountBinding

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .deleteAll: "DELETE FROM draft WHERE account = ?"
        case .deleteSends: "DELETE FROM draft_sent WHERE account = ?"
        }
    }
    /// `uiDraft`.
    var module: SchemaModuleID { .uiDraft }
}

/// The accounts that have drafts.
nonisolated enum DraftAccountsQuery: StoreQuery {
    /// Each account once.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One account.
    typealias Row = DraftAccountRow

    /// The SQL.
    var sql: StaticString { "SELECT DISTINCT account FROM draft" }
    /// `uiDraft`.
    var module: SchemaModuleID { .uiDraft }
}

/// The rooms of one account with a draft in the room or any of its threads, leaving out a draft whose text a send
/// already took (`draft_sent` holds the same sealed bytes), so the sidebar marks only unsent words (C-241).
nonisolated enum DraftRoomsQuery: StoreQuery {
    /// Each room once.
    case ofAccount

    /// The account's key bytes.
    typealias Bindings = DraftAccountBinding
    /// One room.
    typealias Row = DraftRoomRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT DISTINCT d.room_id FROM draft AS d
        LEFT JOIN draft_sent AS s ON s.account = d.account AND s.room_id = d.room_id AND s.thread = d.thread AND s.document = d.document
        WHERE d.account = ?1 AND s.txn_id IS NULL
        """
    }
    /// `uiDraft`.
    var module: SchemaModuleID { .uiDraft }
}

/// One room with a draft.
nonisolated struct DraftRoomRow: SQLRowDecodable, Sendable {
    /// The room ID as stored.
    let room: String

    /// The text of column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.text(0)
    }
}

/// An account key's bytes as the `account` column stores them.
nonisolated struct DraftAccountBinding: SQLBindable {
    /// The bytes.
    let account: [UInt8]

    /// Binds the one column.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try account.bind(to: &cursor)
    }
}

/// One account that has drafts.
nonisolated struct DraftAccountRow: SQLRowDecodable, Sendable {
    /// The account key's bytes.
    let account: [UInt8]

    /// The blob of column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        account = try row.blob(0)
    }
}

/// Every unsent draft of one account with when it was saved, newest first, leaving out a draft whose text a send already
/// took, as `DraftRoomsQuery` does.
nonisolated enum DraftListQuery: StoreQuery {
    /// The account's drafts.
    case ofAccount

    /// The account's key bytes.
    typealias Bindings = DraftAccountBinding
    /// One draft.
    typealias Row = DraftListRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT d.room_id, d.thread, d.document, d.saved_at FROM draft AS d
        LEFT JOIN draft_sent AS s ON s.account = d.account AND s.room_id = d.room_id AND s.thread = d.thread AND s.document = d.document
        WHERE d.account = ?1 AND s.txn_id IS NULL
        ORDER BY d.saved_at DESC
        """
    }
    /// `uiDraft`.
    var module: SchemaModuleID { .uiDraft }
}

/// One listed draft as stored.
nonisolated struct DraftListRow: SQLRowDecodable, Sendable {
    /// `room_id`.
    let room: String
    /// `thread`.
    let thread: String
    /// The sealed document.
    let document: SealedBlob
    /// When it was saved, in Unix milliseconds.
    let savedAt: Int64

    /// Columns 0 to 3.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.text(0)
        thread = try row.text(1)
        document = try row.sealed(2)
        savedAt = try row.int64(3)
    }
}
