package import FabricCore

/// Where an account store is in its life (`store_meta.lifecycle`, backbone 2.6, 3.8; DC 22, row 22.5).
///
/// A store is created as `creating` under a temporary name, renamed into place as `awaitingFirstSync`, and
/// becomes `initialized` in the skeleton's final segment. Readers may read a store awaiting its first sync,
/// so the room list renders skeleton segments as they commit; the agent owns only `initialized` stores.
package enum StoreLifecycle: Int64, PersistedCode, Sendable {
    /// Being created under `store.sqlite.creating`.
    case creating = 1
    /// In place, before the skeleton's final segment.
    case awaitingFirstSync = 2
    /// The first sync committed.
    case initialized = 3
    /// The account was logged out or retired (EI 1.8).
    case retired = 4
}

/// The 16 random bytes that name a store for life (`store_meta.store_id`).
package struct StoreID: Sendable, Hashable {
    /// The bytes.
    package let bytes: [UInt8]

    /// Validates 16 bytes.
    package init(bytes: [UInt8]) throws(IdentifierLengthError) {
        guard bytes.count == 16 else {
            throw .wrongLength(bytes.count)
        }
        self.bytes = bytes
    }

    /// A new random store ID.
    package static func random() -> StoreID {
        StoreID(validated: RandomBytes.sixteen())
    }

    /// Wraps bytes known to be valid.
    private init(validated bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// The `store_meta` row of an account store.
package struct StoreMeta: Sendable, Equatable, SQLRowDecodable {
    /// The store's identity.
    package let storeID: StoreID
    /// The commit counter.
    package let commitSeq: CommitSeq
    /// The lifecycle stage.
    package let lifecycle: StoreLifecycle

    /// Decodes `store_id, commit_seq, lifecycle`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawID = try row.blob(0)
        let rawSeq = try row.int64(1)
        lifecycle = try row.code(StoreLifecycle.self, 2)
        do {
            storeID = try StoreID(bytes: rawID)
        } catch {
            throw row.failure(0, .outOfRange)
        }
        do {
            commitSeq = try CommitSeq(rawSeq)
        } catch {
            throw row.failure(1, .outOfRange)
        }
    }
}

extension WriteTransaction {
    /// Moves the store to `lifecycle` (FabricSync sets `initialized` in the skeleton's final segment).
    package mutating func setLifecycle(_ lifecycle: StoreLifecycle) throws(StoreFailure) {
        try execute(CoreLifecycleStatement.set, lifecycle, effect: .bookkeeping)
    }

    /// The store's `store_meta` row as this transaction sees it.
    package func storeMeta() throws(StoreFailure) -> StoreMeta {
        try CoreQueries.single(query(CoreMetaQuery.meta, NoBindings()))
    }
}

extension ReadTransaction {
    /// The store's `store_meta` row in this snapshot.
    package func storeMeta() throws(StoreFailure) -> StoreMeta {
        try CoreQueries.single(query(CoreMetaQuery.meta, NoBindings()))
    }
}

/// Helpers over the core module's one-row tables.
enum CoreQueries {
    /// The one row a one-row table must hold; anything else is a damaged store.
    static func single<Row>(_ rows: [Row]) throws(StoreFailure) -> Row {
        guard rows.count == 1, let row = rows.first else {
            throw .corruptRow(RowLocation(module: .core, column: "id", defect: .missingColumn))
        }
        return row
    }
}

/// Reads `store_meta`.
enum CoreMetaQuery: StoreQuery {
    /// The one row.
    case meta

    /// No parameters.
    typealias Bindings = NoBindings
    /// The decoded row.
    typealias Row = StoreMeta

    /// The SQL.
    var sql: StaticString { "SELECT store_id, commit_seq, lifecycle FROM store_meta WHERE id = 1" }
    /// The core module.
    var module: SchemaModuleID { .core }
}

/// Writes `store_meta.lifecycle`.
enum CoreLifecycleStatement: StoreStatement {
    /// Sets the lifecycle code.
    case set

    /// The lifecycle.
    typealias Bindings = StoreLifecycle

    /// The SQL.
    var sql: StaticString { "UPDATE store_meta SET lifecycle = ? WHERE id = 1" }
    /// The core module.
    var module: SchemaModuleID { .core }
}

/// The writer's own statements on `store_meta` and `ownership` (backbone 3.2).
enum CoreWriterQuery: StoreQuery {
    /// The stored generation (the fence check).
    case generation
    /// `commit_seq + 1`, returning the new value.
    case advanceCommitSeq

    /// No parameters.
    typealias Bindings = NoBindings
    /// One integer.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .generation: "SELECT generation FROM ownership WHERE id = 1"
        case .advanceCommitSeq: "UPDATE store_meta SET commit_seq = commit_seq + 1 WHERE id = 1 RETURNING commit_seq"
        }
    }

    /// The core module.
    var module: SchemaModuleID { .core }
}

/// The acquisition's generation bump (backbone 3.2 step 4).
enum CoreOwnershipQuery: StoreQuery {
    /// `generation + 1` with the new holder, returning the new generation.
    case bump

    /// Holder role, pid and build.
    typealias Bindings = Parameters<String, Int64, BuildNumber>
    /// The new generation.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE ownership SET generation = generation + 1, holder_role = ?, holder_pid = ?, holder_build = ?,
          acquired_commit = (SELECT commit_seq FROM store_meta WHERE id = 1)
        WHERE id = 1 RETURNING generation
        """
    }

    /// The core module.
    var module: SchemaModuleID { .core }
}

/// Writes the first rows of a new account store (backbone 3.8), or gives a copy of a created store its own identity
/// (`AccountStoreFile.adopt`, CR-W13-28): the same columns and values, as an `UPDATE` of the copied row.
enum CoreCreationStatement: StoreStatement {
    /// The `store_meta` row.
    case meta
    /// The copied `store_meta` row, rewritten to what `meta` writes.
    case adoptedMeta

    /// Store ID and lifecycle.
    typealias Bindings = Parameters<[UInt8], StoreLifecycle>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .meta: "INSERT INTO store_meta (id, store_id, commit_seq, lifecycle) VALUES (1, ?, 0, ?)"
        case .adoptedMeta: "UPDATE store_meta SET store_id = ?, commit_seq = 0, lifecycle = ? WHERE id = 1"
        }
    }
    /// The core module.
    var module: SchemaModuleID { .core }
}

/// Writes the first `ownership` row of a new account store: generation 0, held by its creator; or rewrites a copied
/// store's row to the same values for its own creator (`AccountStoreFile.adopt`, CR-W13-28).
enum CoreCreationOwnershipStatement: StoreStatement {
    /// The `ownership` row.
    case ownership
    /// The copied `ownership` row, rewritten to what `ownership` writes.
    case adoptedOwnership

    /// Holder role, pid and build.
    typealias Bindings = Parameters<String, Int64, BuildNumber>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .ownership:
            """
            INSERT INTO ownership (id, generation, holder_role, holder_pid, holder_build, acquired_commit)
            VALUES (1, 0, ?, ?, ?, 0)
            """
        case .adoptedOwnership:
            """
            UPDATE ownership SET generation = 0, holder_role = ?, holder_pid = ?, holder_build = ?, acquired_commit = 0
            WHERE id = 1
            """
        }
    }

    /// The core module.
    var module: SchemaModuleID { .core }
}
