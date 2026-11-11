import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import Foundation

/// A bound crypto store with many inbound sessions planted directly in SQL, for the backup tests that need
/// row counts no merge could produce quickly: the rows are complete except for a ratchet that is never opened
/// (version changes and eligibility read no ratchet).
struct BackupUnitStore {
    /// The bound store.
    let bound: BoundStore

    /// A fresh bound store holding `sessions` sessions of one room, each marked as held by `generation` (or
    /// never uploaded when it is `nil`).
    static func with(sessions: Int64, uploadedTo generation: Int64?) async throws -> BackupUnitStore {
        let bound = try await CryptoStore.bound()
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try Self.plant(sessions: sessions, uploadedTo: generation, in: &txn)
        }
        return BackupUnitStore(bound: bound)
    }

    /// Plants `sessions` sessions of `room()` into the store `txn` writes, interning the room first, each marked as held
    /// by `generation` (or never uploaded when it is `nil`); their IDs are `planted-1`, `planted-2` and so on, each at row
    /// version 1.
    static func plant(sessions: Int64, uploadedTo generation: Int64?, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try txn.intern(try Self.room())
        try txn.execute(PlantedSessions.insert, Parameters(sessions, generation), effect: .bookkeeping)
    }

    /// The room every planted session belongs to.
    static func room() throws(StoreFailure) -> RoomId {
        do {
            return try RoomId("!planted:fabric.test")
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "room id"))
        }
    }

    /// A known version `name` whose `auth_data` names `publicKey`.
    static func version(_ name: String, publicKey: String) throws -> KnownBackupVersion {
        try KnownBackupVersion(
            version: try BackupVersion(name),
            rawAuthData: JSONValue.object(JSONObject(members: [JSONObject.Member(key: "public_key", value: .string(publicKey))])).encoded())
    }

    /// The changes SQLite counted on the writer's connection so far.
    static func totalChanges(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64 {
        try txn.query(TotalChanges.read, NoBindings()).first ?? 0
    }

    /// The sum of every session's `backed_up_gen`, a fingerprint of the column.
    static func generationSum(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64 {
        try txn.query(GenerationSum.read, NoBindings()).first ?? 0
    }
}

/// Plants sessions with a recursive select.
private enum PlantedSessions: StoreStatement {
    /// The insert.
    case insert

    /// The count and the generation they are held by.
    typealias Bindings = Parameters<Int64, Int64?>

    /// The SQL.
    var sql: StaticString {
        """
        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?1)
        INSERT INTO inbound_megolm
          (session_id, room_nid, sender_curve, sender_user_nid, claimed_ed25519, signing_key, first_index, ratchet, capability,
           provenance, provenance_ref, shared_history, backed_up_gen, row_version)
        SELECT 'planted-' || i, (SELECT room_nid FROM room_ref LIMIT 1), zeroblob(32), 1, zeroblob(32), zeroblob(32), 0, zeroblob(64), 2, 2,
               X'7B7D', 2, ?2, 1
        FROM n
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The connection's change counter.
private enum TotalChanges: StoreQuery {
    /// The read.
    case read

    /// No parameters.
    typealias Bindings = NoBindings
    /// The counter.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT total_changes()" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The sum of `backed_up_gen`.
private enum GenerationSum: StoreQuery {
    /// The read.
    case read

    /// No parameters.
    typealias Bindings = NoBindings
    /// The sum.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT coalesce(sum(backed_up_gen), 0) FROM inbound_megolm" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
