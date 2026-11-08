package import FabricCore
package import FabricStore

/// Which inbound sessions still need uploading to the current backup version (EI 1.27): those whose
/// `backed_up_gen` is absent or older than the backup generation, found through the index
/// `inbound_megolm_by_backup` and never by a scan, whatever path delivered the session (backup report mode 7).
///
/// ```swift
/// let next = try BackupEligibility.next(limit: 100, generation: state.generation, in: snapshot)
/// let recorded = try BackupEligibility.markUploaded(item, generation: generation, in: &txn)
/// ```
package enum BackupEligibility {
    /// At most `limit` eligible sessions: never-uploaded ones first, then those uploaded to an older version.
    package static func next<Source: CryptoStateSource & ~Copyable>(
        limit: Int, generation: BackupGeneration, in source: borrowing Source
    ) throws(StoreFailure) -> [EligibleSession] {
        let never = try source.query(NeverUploadedQuery.next, Int64(limit))
        guard never.count < limit else {
            return never
        }
        return never + (try source.query(OlderGenerationQuery.next, Parameters(generation.value, Int64(limit - never.count))))
    }

    /// How many sessions are eligible now.
    package static func count<Source: CryptoStateSource & ~Copyable>(generation: BackupGeneration, in source: borrowing Source)
        throws(StoreFailure) -> Int64
    {
        try source.query(EligibleCountQuery.count, generation.value).first ?? 0
    }

    /// How many sessions the store holds, uploaded or not: what signing out loses when no backup this Mac trusts holds
    /// any of them (EI 1.11's logout confirmation).
    package static func stored<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> Int64 {
        try source.query(StoredCountQuery.count, NoBindings()).first ?? 0
    }

    /// Records that `session`, at `rowVersion`, is held by the backup of `generation`; a session whose row
    /// changed since it was read (a better copy arrived) stays eligible. Returns whether the row was marked.
    @discardableResult
    package static func markUploaded(
        _ session: MegolmSessionId, rowVersion: RowVersion, generation: BackupGeneration, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> Bool {
        try txn.execute(
            UploadedMark.mark, Parameters(generation.value, session.rawValue, rowVersion.value), effect: .changes([.keyBackup: [.account]]))
        return try txn.query(MarkedProbe.probe, Parameters(session.rawValue, generation.value)).first == 1
    }

    /// Records that the held copy of `session` came from the backup of `generation` itself (a restore or fetch
    /// stored or improved it), so it is not uploaded back to where it came from.
    package static func markRestored(_ session: MegolmSessionId, generation: BackupGeneration, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(RestoredMark.mark, Parameters(generation.value, session.rawValue), effect: .changes([.keyBackup: [.account]]))
    }
}

/// One eligible session: its ID, its room and the row version it was read at.
package struct EligibleSession: Sendable, Hashable, SQLRowDecodable {
    /// The session.
    package let session: MegolmSessionId
    /// Its room.
    package let room: RoomId
    /// The row version it was read at.
    package let rowVersion: RowVersion

    /// Decodes `session_id, room_id, row_version`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let session = try? MegolmSessionId(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        guard let room = try? RoomId(try row.text(1)) else {
            throw row.failure(1, .outOfRange)
        }
        self.session = session
        self.room = room
        rowVersion = try row.rowVersion(2)
    }
}

/// Sessions never uploaded.
private enum NeverUploadedQuery: StoreQuery {
    /// The next ones.
    case next

    /// The limit.
    typealias Bindings = Int64
    /// One session.
    typealias Row = EligibleSession

    /// The SQL; the index on `backed_up_gen` serves the `IS NULL` range.
    var sql: StaticString {
        """
        SELECT m.session_id, r.room_id, m.row_version FROM inbound_megolm AS m JOIN room_ref AS r ON r.room_nid = m.room_nid
        WHERE m.backed_up_gen IS NULL LIMIT ?
        """
    }

    /// Runs on every wakeup of the upload job.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Sessions uploaded to an older version.
private enum OlderGenerationQuery: StoreQuery {
    /// The next ones.
    case next

    /// The generation and the limit.
    typealias Bindings = Parameters<Int64, Int64>
    /// One session.
    typealias Row = EligibleSession

    /// The SQL; the index on `backed_up_gen` serves the range below the generation.
    var sql: StaticString {
        """
        SELECT m.session_id, r.room_id, m.row_version FROM inbound_megolm AS m JOIN room_ref AS r ON r.room_nid = m.room_nid
        WHERE m.backed_up_gen < ?1 LIMIT ?2
        """
    }

    /// Runs on every wakeup of the upload job.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Counts the eligible sessions.
private enum EligibleCountQuery: StoreQuery {
    /// The count.
    case count

    /// The generation.
    typealias Bindings = Int64
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT (SELECT count(*) FROM inbound_megolm WHERE backed_up_gen IS NULL)
             + (SELECT count(*) FROM inbound_megolm WHERE backed_up_gen < ?1)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Counts every stored session.
private enum StoredCountQuery: StoreQuery {
    /// The count.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM inbound_megolm" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Marks one session uploaded unless its row changed.
private enum UploadedMark: StoreStatement {
    /// The mark.
    case mark

    /// Generation, session ID and the row version read.
    typealias Bindings = Parameters<Int64, String, Int64>

    /// The SQL.
    var sql: StaticString { "UPDATE inbound_megolm SET backed_up_gen = ?1 WHERE session_id = ?2 AND row_version = ?3" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Marks one session as held by the backup it was restored from.
private enum RestoredMark: StoreStatement {
    /// The mark.
    case mark

    /// Generation and session ID.
    typealias Bindings = Parameters<Int64, String>

    /// The SQL.
    var sql: StaticString { "UPDATE inbound_megolm SET backed_up_gen = ?1 WHERE session_id = ?2" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Whether one session is marked for a generation.
private enum MarkedProbe: StoreQuery {
    /// The probe.
    case probe

    /// Session ID and generation.
    typealias Bindings = Parameters<String, Int64>
    /// 1 when marked.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM inbound_megolm WHERE session_id = ?1 AND backed_up_gen = ?2" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
