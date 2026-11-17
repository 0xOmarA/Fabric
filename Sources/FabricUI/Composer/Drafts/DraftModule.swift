package import FabricStore

/// The composer's schema module of `ui.sqlite` (ES 1.8.14): one sealed draft per account, room and thread.
///
/// `ui.sqlite` is crash-safe with `CorruptionPolicy.recreate` (backbone 2.4): a draft is convenience, never primary
/// data, so a damaged file is renamed aside (Settings → Storage can still recover its drafts) and a new one starts
/// empty. Like every non-fenced database it evolves additively (backbone 3.8). The file's other modules (scroll
/// anchors, selection) belong to their own owners; the app's composition root opens the file once with all of them,
/// and `SchemaModuleSet.uiDrafts` is the set of this module alone, for the composer's tests.
nonisolated package enum DraftModule: SchemaModule {
    /// `uiDraft`.
    package static let id = SchemaModuleID.uiDraft
    /// Version 1.
    package static let currentVersion = SchemaVersion.first
    /// Every build reads version 1.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 1.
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
    ]
    /// No steps yet.
    package static let steps: [MigrationStep] = []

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

    /// Account, room, thread and (for `upsert`) the sealed document; `delete` binds the first three.
    typealias Bindings = DraftBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .upsert:
            "INSERT INTO draft (account, room_id, thread, document) VALUES (?, ?, ?, ?) ON CONFLICT (account, room_id, thread) DO UPDATE SET document = excluded.document"
        case .delete: "DELETE FROM draft WHERE account = ? AND room_id = ? AND thread = ?"
        }
    }

    /// `uiDraft`.
    var module: SchemaModuleID { .uiDraft }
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
        case .sealed(let blob): try blob.bind(to: &cursor)
        case .none: break
        }
    }
}

/// Whether a statement binds a sealed document.
nonisolated enum DraftDocumentBinding: Sendable {
    /// The key only.
    case none
    /// The key and this document.
    case sealed(SealedBlob)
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

    /// The account key's bytes.
    typealias Bindings = DraftAccountBinding

    /// The SQL.
    var sql: StaticString { "DELETE FROM draft WHERE account = ?" }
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
