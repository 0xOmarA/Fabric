package import FabricCore

/// The per-scope quarantine of backbone 2.7 and 3.2, bounded by keys.
///
/// A room that faults on every batch keeps one `quarantine` row (first and last commit, the number of
/// quarantined deltas, the first failure and the first raw delta) and at most one `quarantine_item` per key
/// of the residue the server will not send again; no cap ever deletes what a repair still needs. Rows are
/// deleted only by the room's successful repair (or by forgetting the room).
extension WriteTransaction {
    /// Records one quarantined delta of `scope`: the first delta creates the row with its failure and raw bytes;
    /// later deltas only advance `last_commit` and count.
    package mutating func recordQuarantinedDelta(_ scope: DirtyScope, failure: StoreFailure, raw: QuarantineRaw)
        throws(StoreFailure)
    {
        let stored = try raw.stored(column: QuarantineColumns.firstRaw, rowKey: Array(scope.encoded.utf8), sealing: self)
        try execute(
            QuarantineStatement.upsertDelta, Parameters(scope.encoded, failure.caseName, stored),
            effect: .changes([.health: [scope]]))
    }

    /// Keeps the latest value of one residue key of `scope` (an own receipt per type and thread, room account
    /// data per type, stripped state; DC 6.9).
    package mutating func upsertQuarantineItem(_ scope: DirtyScope, key: QuarantineItemKey, raw: QuarantineRaw)
        throws(StoreFailure)
    {
        let rowKey = Array((scope.encoded + "|" + key.rawValue).utf8)
        let stored = try raw.stored(column: QuarantineColumns.itemRaw, rowKey: rowKey, sealing: self)
        try execute(
            QuarantineItemStatement.upsert, Parameters(scope.encoded, key.rawValue, stored),
            effect: .changes([.health: [scope]]))
    }

    /// Deletes the quarantine rows of `scope` after its successful repair.
    package mutating func clearQuarantine(_ scope: DirtyScope) throws(StoreFailure) {
        try execute(QuarantineClearStatement.items, scope.encoded, effect: .changes([.health: [scope]]))
        try execute(QuarantineClearStatement.record, scope.encoded, effect: .changes([.health: [scope]]))
    }

    /// The quarantine state of `scope` as this transaction sees it.
    package func quarantine(of scope: DirtyScope) throws(StoreFailure) -> QuarantineState {
        try QuarantineState(rows: query(QuarantineRecordQuery.byScope, scope.encoded))
    }

    /// The residue items of `scope`, by key, unsealed.
    package func quarantineItems(of scope: DirtyScope) throws(StoreFailure) -> [QuarantineItem] {
        try query(QuarantineItemQuery.byScope, scope.encoded).map { row throws(StoreFailure) in
            QuarantineItem(
                key: row.key,
                raw: try row.raw.opened(
                    column: QuarantineColumns.itemRaw, rowKey: Array((scope.encoded + "|" + row.key.rawValue).utf8),
                    sealing: self),
                commitSeq: row.commitSeq)
        }
    }
}

extension ReadTransaction {
    /// The quarantine state of `scope` in this snapshot.
    package func quarantine(of scope: DirtyScope) throws(StoreFailure) -> QuarantineState {
        try QuarantineState(rows: query(QuarantineRecordQuery.byScope, scope.encoded))
    }

    /// The number of residue items of `scope` in this snapshot.
    package func quarantineItemCount(of scope: DirtyScope) throws(StoreFailure) -> Int {
        try query(QuarantineItemQuery.byScope, scope.encoded).count
    }
}

/// Whether a scope is quarantined.
package enum QuarantineState: Sendable, Equatable {
    /// No quarantine row exists for the scope.
    case clear
    /// The scope's quarantine row.
    case quarantined(QuarantineRecord)

    /// The state of at most one row.
    fileprivate init(rows: [QuarantineRecord]) throws(StoreFailure) {
        guard let row = rows.first else {
            self = .clear
            return
        }
        guard rows.count == 1 else {
            throw .corruptRow(RowLocation(module: .core, column: "quarantine.scope", defect: .outOfRange))
        }
        self = .quarantined(row)
    }
}

/// One `quarantine` row.
package struct QuarantineRecord: Sendable, Equatable, SQLRowDecodable {
    /// The commit of the first quarantined delta since the last repair.
    package let firstCommit: CommitSeq
    /// The commit of the latest quarantined delta.
    package let lastCommit: CommitSeq
    /// Quarantined deltas since the last successful repair.
    package let deltas: Int64
    /// The `StoreFailure` case name of the first failure.
    package let failure: String

    /// Decodes `first_commit, last_commit, deltas, failure`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        let first = try row.int64(0)
        let last = try row.int64(1)
        deltas = try row.int64(2)
        failure = try row.text(3)
        do {
            firstCommit = try CommitSeq(first)
            lastCommit = try CommitSeq(last)
        } catch {
            throw row.failure(0, .outOfRange)
        }
    }
}

/// One residue item with its raw bytes opened.
package struct QuarantineItem: Sendable, Equatable {
    /// The owner-defined key.
    package let key: QuarantineItemKey
    /// The latest raw value, unsealed when it was sealed.
    package let raw: [UInt8]
    /// The commit that wrote it.
    package let commitSeq: CommitSeq
}

/// The owner-defined key of a residue item (DC 6.9), such as `receipt:m.read:main`.
package struct QuarantineItemKey: Sendable, Hashable {
    /// The key text.
    package let rawValue: String

    /// A key.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// The raw bytes of a quarantined delta or residue item, and whether they are sealed in the store.
///
/// Stored with a one-byte form tag before the bytes (0 plain, 1 sealed), so a reader opens each value the way
/// it was written; content of encrypted rooms is sealed (backbone 3.2).
package enum QuarantineRaw: Sendable, Equatable {
    /// Stored as received (unencrypted rooms).
    case plain([UInt8])
    /// Sealed under the store's key (encrypted-room content).
    case sealed([UInt8])

    /// The tagged bytes to store.
    fileprivate func stored(column: SealedColumn, rowKey: [UInt8], sealing transaction: borrowing WriteTransaction)
        throws(StoreFailure) -> [UInt8]
    {
        switch self {
        case .plain(let bytes): [0] + bytes
        case .sealed(let bytes): [1] + (try transaction.seal(bytes, column: column, rowKey: rowKey)).bytes
        }
    }
}

/// A stored, tagged raw value.
private struct StoredQuarantineRaw: Sendable {
    /// The tagged bytes.
    let bytes: [UInt8]

    /// The value with its tag removed and opened.
    func opened(column: SealedColumn, rowKey: [UInt8], sealing transaction: borrowing WriteTransaction)
        throws(StoreFailure) -> [UInt8]
    {
        switch bytes.first {
        case 0: return Array(bytes.dropFirst())
        case 1: return try transaction.unseal(SealedBlob(bytes: Array(bytes.dropFirst())), column: column, rowKey: rowKey)
        default: throw .corruptRow(column.location(.sealedFormat))
        }
    }
}

/// The sealed columns of the quarantine tables.
private enum QuarantineColumns {
    /// `quarantine.first_raw`.
    static let firstRaw = SealedColumn(module: .core, table: "quarantine", column: "first_raw")
    /// `quarantine_item.raw`.
    static let itemRaw = SealedColumn(module: .core, table: "quarantine_item", column: "raw")
}

/// One `quarantine_item` row before opening.
private struct QuarantineItemRow: Sendable, SQLRowDecodable {
    /// The key.
    let key: QuarantineItemKey
    /// The tagged raw bytes.
    let raw: StoredQuarantineRaw
    /// The commit.
    let commitSeq: CommitSeq

    /// Decodes `item_key, raw, commit_seq`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = QuarantineItemKey(try row.text(0))
        raw = StoredQuarantineRaw(bytes: try row.blob(1))
        let seq = try row.int64(2)
        do {
            commitSeq = try CommitSeq(seq)
        } catch {
            throw row.failure(2, .outOfRange)
        }
    }
}

/// Upserts a quarantined delta.
private enum QuarantineStatement: StoreStatement {
    /// Creates the scope's row or counts one more delta.
    case upsertDelta

    /// Scope, failure name and tagged raw bytes.
    typealias Bindings = Parameters<String, String, [UInt8]>

    /// The SQL; this transaction commits as `commit_seq + 1`.
    var sql: StaticString {
        """
        INSERT INTO quarantine (scope, first_commit, last_commit, deltas, failure, first_raw)
        VALUES (?1, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1), (SELECT commit_seq + 1 FROM store_meta WHERE id = 1),
                1, ?2, ?3)
        ON CONFLICT (scope) DO UPDATE SET last_commit = excluded.last_commit, deltas = deltas + 1
        """
    }
    /// The core module.
    var module: SchemaModuleID { .core }
}

/// Upserts a residue item.
private enum QuarantineItemStatement: StoreStatement {
    /// Keeps the latest value per key.
    case upsert

    /// Scope, key and tagged raw bytes.
    typealias Bindings = Parameters<String, String, [UInt8]>

    /// The SQL; this transaction commits as `commit_seq + 1`.
    var sql: StaticString {
        """
        INSERT INTO quarantine_item (scope, item_key, raw, commit_seq)
        VALUES (?1, ?2, ?3, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (scope, item_key) DO UPDATE SET raw = excluded.raw, commit_seq = excluded.commit_seq
        """
    }
    /// The core module.
    var module: SchemaModuleID { .core }
}

/// Deletes a scope's quarantine rows.
private enum QuarantineClearStatement: StoreStatement {
    /// The residue items.
    case items
    /// The quarantine row.
    case record

    /// The scope.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .items: "DELETE FROM quarantine_item WHERE scope = ?"
        case .record: "DELETE FROM quarantine WHERE scope = ?"
        }
    }
    /// The core module.
    var module: SchemaModuleID { .core }
}

/// Reads a scope's quarantine row.
private enum QuarantineRecordQuery: StoreQuery {
    /// By scope.
    case byScope

    /// The scope.
    typealias Bindings = String
    /// The row.
    typealias Row = QuarantineRecord

    /// The SQL.
    var sql: StaticString { "SELECT first_commit, last_commit, deltas, failure FROM quarantine WHERE scope = ?" }
    /// The core module.
    var module: SchemaModuleID { .core }
}

/// Reads a scope's residue items.
private enum QuarantineItemQuery: StoreQuery {
    /// By scope, in key order.
    case byScope

    /// The scope.
    typealias Bindings = String
    /// One item row.
    typealias Row = QuarantineItemRow

    /// The SQL.
    var sql: StaticString { "SELECT item_key, raw, commit_seq FROM quarantine_item WHERE scope = ? ORDER BY item_key" }
    /// The core module.
    var module: SchemaModuleID { .core }
}

extension StoreFailure {
    /// The case name persisted in `quarantine.failure`.
    package var caseName: String {
        switch self {
        case .fenced: "fenced"
        case .positionMoved: "positionMoved"
        case .diskFull: "diskFull"
        case .io: "io"
        case .busy: "busy"
        case .corrupt: "corrupt"
        case .corruptRow: "corruptRow"
        case .corruptProjection: "corruptProjection"
        case .schemaTooNew: "schemaTooNew"
        case .sealingKeyUnavailable: "sealingKeyUnavailable"
        case .constraint: "constraint"
        case .projectionOrder: "projectionOrder"
        }
    }
}
