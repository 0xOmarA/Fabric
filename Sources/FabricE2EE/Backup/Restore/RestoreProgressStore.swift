package import FabricCore
package import FabricStore

/// The repository of `restore_progress` (EI 1.5, 1.27): one row per room the store knows for each version a
/// full restore ran against, so a killed restore resumes at the first room that is not done (backup report
/// mode 4), with the counts of imported and refused sessions it showed so far.
///
/// Rooms are restored newest activity first: the next pending room is chosen at read time by the room
/// summary's bump order, rooms without a summary last. Every write marks `keyBackup` at the account scope,
/// which the restore progress UI and the identity operations waiting for a restore (W8.2) observe.
///
/// ```swift
/// try RestoreProgressStore.seed(version, in: &txn)
/// let next = try RestoreProgressStore.nextPending(version, in: snapshot)
/// ```
package enum RestoreProgressStore {
    /// Creates a pending row for every room the store knows, keeping rows that exist.
    package static func seed(_ version: BackupVersion, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(SeedStatement.seed, version.rawValue, effect: Self.effect)
    }

    /// Starts the restore against `version` afresh (a `resetBackup` restoring first, EI 1.27): every row of an earlier
    /// restore of it is dropped and a pending row is created for every room the store knows, so every room is
    /// fetched again and keys uploaded since that restore are restored too (C73).
    package static func restart(_ version: BackupVersion, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(VersionRowsDelete.delete, version.rawValue, effect: Self.effect)
        try seed(version, in: &txn)
    }

    /// Whether a restore against `version` was started.
    package static func isSeeded<Source: CryptoStateSource & ~Copyable>(_ version: BackupVersion, in source: borrowing Source)
        throws(StoreFailure) -> Bool
    {
        try source.query(SeededProbe.probe, version.rawValue).first ?? 0 > 0
    }

    /// Whether the store knows any room, so that a seed writes at least one row (`seed(_:in:)` creates one per room the
    /// store knows, and a version is seeded once it has a row).
    package static func hasRoomsToSeed<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> Bool {
        try source.query(KnownRoomProbe.probe, NoBindings()).first ?? 0 > 0
    }

    /// The pending room with the newest activity.
    package static func nextPending<Source: CryptoStateSource & ~Copyable>(_ version: BackupVersion, in source: borrowing Source)
        throws(StoreFailure) -> PendingRestoreRoom?
    {
        try source.query(NextPendingQuery.next, version.rawValue).first
    }

    /// The state of `room`'s restore against `version`, if a row exists.
    package static func state<Source: CryptoStateSource & ~Copyable>(
        of room: RoomNid, version: BackupVersion, in source: borrowing Source
    ) throws(StoreFailure) -> RestoreRoomState? {
        try source.query(RoomStateQuery.read, Parameters(version.rawValue, room)).first
    }

    /// The counts `room`'s row holds for `version`, if a row exists.
    package static func counts<Source: CryptoStateSource & ~Copyable>(
        of room: RoomNid, version: BackupVersion, in source: borrowing Source
    ) throws(StoreFailure) -> RestoreRoomCounts? {
        try source.query(RoomCountsQuery.read, Parameters(version.rawValue, room)).first
    }

    /// Adds counts to `room`'s row and, when `finished`, sets its final state.
    package static func record(
        _ room: RoomNid, version: BackupVersion, imported: Int64, rejected: Int64, state: RestoreRoomState,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(ProgressUpdate.update, Parameters(imported, rejected, state, version.rawValue, room), effect: Self.effect)
    }

    /// Records `room` as restored against `version` by a path outside the restore job (a history share restores
    /// its room first).
    ///
    /// The rows of a version are what says its restore started (`isSeeded`), so the room's row alone would end
    /// the restore before any other room is fetched when the share runs first. The same transaction therefore
    /// seeds the pending row of every room the store knows (keeping rows that exist) before it marks `room`
    /// done: the restore job then finds the version started and fetches every other room.
    package static func markRestored(
        _ room: RoomNid, version: BackupVersion, imported: Int64, rejected: Int64, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try seed(version, in: &txn)
        try txn.execute(RoomDoneUpsert.upsert, Parameters(version.rawValue, room, imported, rejected), effect: Self.effect)
    }

    /// The totals of the restore against `version`.
    package static func summary<Source: CryptoStateSource & ~Copyable>(_ version: BackupVersion, in source: borrowing Source)
        throws(StoreFailure) -> RestoreSummary
    {
        try source.query(SummaryQuery.totals, version.rawValue).first ?? RestoreSummary(pending: 0, done: 0, failed: 0, imported: 0, rejected: 0)
    }

    /// The change every write records.
    private static let effect = StatementEffect.changes([.keyBackup: [.account]])
}

/// A room whose restore is pending.
package struct PendingRestoreRoom: Sendable, Hashable, SQLRowDecodable {
    /// Its integer.
    package let room: RoomNid
    /// Its ID.
    package let roomId: RoomId
    /// The counts its row held when it was read: the restore job compares them with what its last commit
    /// wrote to learn whether that commit happened.
    package let counts: RestoreRoomCounts

    /// Decodes `room_nid, room_id, imported, rejected`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.roomNid(0)
        guard let id = try? RoomId(try row.text(1)) else {
            throw row.failure(1, .outOfRange)
        }
        roomId = id
        counts = RestoreRoomCounts(imported: try row.int64(2), rejected: try row.int64(3))
    }
}

/// The session counts of one room's restore row.
package struct RestoreRoomCounts: Sendable, Hashable, SQLRowDecodable {
    /// Sessions imported.
    package let imported: Int64
    /// Sessions refused.
    package let rejected: Int64

    /// Counts from their parts.
    package init(imported: Int64, rejected: Int64) {
        self.imported = imported
        self.rejected = rejected
    }

    /// Decodes `imported, rejected`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        imported = try row.int64(0)
        rejected = try row.int64(1)
    }
}

/// The totals of one restore.
package struct RestoreSummary: Sendable, Equatable, SQLRowDecodable {
    /// Rooms not fetched yet.
    package let pending: Int64
    /// Rooms done.
    package let done: Int64
    /// Rooms whose fetch the server refused.
    package let failed: Int64
    /// Sessions imported.
    package let imported: Int64
    /// Sessions refused.
    package let rejected: Int64

    /// Totals from their parts.
    package init(pending: Int64, done: Int64, failed: Int64, imported: Int64, rejected: Int64) {
        self.pending = pending
        self.done = done
        self.failed = failed
        self.imported = imported
        self.rejected = rejected
    }

    /// Decodes the five totals.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        pending = try row.int64(0)
        done = try row.int64(1)
        failed = try row.int64(2)
        imported = try row.int64(3)
        rejected = try row.int64(4)
    }
}

/// Creates the pending rows.
private enum SeedStatement: StoreStatement {
    /// The seed.
    case seed

    /// The version.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR IGNORE INTO restore_progress (version, room_nid, state, imported, rejected)
        SELECT ?1, room_nid, 1, 0, 0 FROM room_ref
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Drops every row of a version.
private enum VersionRowsDelete: StoreStatement {
    /// The delete.
    case delete

    /// The version.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM restore_progress WHERE version = ?1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Whether the store knows any room.
private enum KnownRoomProbe: StoreQuery {
    /// The probe.
    case probe

    /// No bindings.
    typealias Bindings = NoBindings
    /// 1 when a room is known.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT EXISTS (SELECT 1 FROM room_ref)" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Whether any row exists for a version.
private enum SeededProbe: StoreQuery {
    /// The probe.
    case probe

    /// The version.
    typealias Bindings = String
    /// 1 when seeded.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT EXISTS (SELECT 1 FROM restore_progress WHERE version = ?)" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The pending room with the newest activity.
private enum NextPendingQuery: StoreQuery {
    /// The next room.
    case next

    /// The version.
    typealias Bindings = String
    /// The room.
    typealias Row = PendingRestoreRoom

    /// The SQL.
    var sql: StaticString {
        """
        SELECT p.room_nid, r.room_id, p.imported, p.rejected FROM restore_progress AS p
        JOIN room_ref AS r ON r.room_nid = p.room_nid
        LEFT JOIN room_summary AS s ON s.room_nid = p.room_nid
        WHERE p.version = ?1 AND p.state = 1
        ORDER BY s.bump_ts IS NULL, s.bump_ts DESC, p.room_nid DESC LIMIT 1
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// One room's state.
private enum RoomStateQuery: StoreQuery {
    /// The read.
    case read

    /// The version and the room.
    typealias Bindings = Parameters<String, RoomNid>
    /// The state.
    typealias Row = RestoreRoomState

    /// The SQL.
    var sql: StaticString { "SELECT state FROM restore_progress WHERE version = ?1 AND room_nid = ?2" }

    /// Runs per undecryptable event while a backup is usable.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// One room's counts.
private enum RoomCountsQuery: StoreQuery {
    /// The read.
    case read

    /// The version and the room.
    typealias Bindings = Parameters<String, RoomNid>
    /// The counts.
    typealias Row = RestoreRoomCounts

    /// The SQL.
    var sql: StaticString { "SELECT imported, rejected FROM restore_progress WHERE version = ?1 AND room_nid = ?2" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Adds counts and sets the state.
private enum ProgressUpdate: StoreStatement {
    /// The update.
    case update

    /// Imported, rejected, state, version, room.
    typealias Bindings = Parameters<Int64, Int64, RestoreRoomState, String, RoomNid>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE restore_progress SET imported = imported + ?1, rejected = rejected + ?2, state = ?3
        WHERE version = ?4 AND room_nid = ?5
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Marks one room restored, creating its row.
private enum RoomDoneUpsert: StoreStatement {
    /// The upsert.
    case upsert

    /// Version, room, imported, rejected.
    typealias Bindings = Parameters<String, RoomNid, Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO restore_progress (version, room_nid, state, imported, rejected) VALUES (?1, ?2, 2, ?3, ?4)
        ON CONFLICT (version, room_nid) DO UPDATE SET state = 2, imported = imported + ?3, rejected = rejected + ?4
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The totals of a version.
private enum SummaryQuery: StoreQuery {
    /// The totals.
    case totals

    /// The version.
    typealias Bindings = String
    /// The totals.
    typealias Row = RestoreSummary

    /// The SQL.
    var sql: StaticString {
        """
        SELECT coalesce(sum(state = 1), 0), coalesce(sum(state = 2), 0), coalesce(sum(state = 3), 0),
               coalesce(sum(imported), 0), coalesce(sum(rejected), 0)
        FROM restore_progress WHERE version = ?
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// A restore room state decodes from its one column.
extension RestoreRoomState: SQLRowDecodable {
    /// Decodes `state`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        self = try row.code(RestoreRoomState.self, 0)
    }
}
