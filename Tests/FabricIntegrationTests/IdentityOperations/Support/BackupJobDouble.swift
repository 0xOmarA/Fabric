import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import Synchronization

/// The backup jobs (W8.3) as a double: it writes the rows the real jobs write (`backup_state`, `restore_progress`,
/// `inbound_megolm.backed_up_gen`) and records what the identity operations asked of it, so a test can drive the
/// rows the operations wait on and assert that no restore was started (EI 1.27; PLAN W8.2: "this package's tests
/// drive those rows with job doubles").
final class BackupJobDouble: BackupVersionRecording {
    /// What the operations asked for.
    private let calls = Mutex<[BackupJobCall]>([])
    /// The versions whose restore was asked for, as they are asked for (the writer is serial, so a test's write
    /// after the signal runs after the asking transaction committed).
    let restores: AsyncStream<BackupVersionID>
    /// The continuation of `restores`.
    private let restoreContinuation: AsyncStream<BackupVersionID>.Continuation
    /// The versions adopted, as they are adopted (buffered from the double's creation, so a setup's own adoption
    /// comes first), so a test can play the upload job once a new version is current (same ordering as `restores`).
    let adoptions: AsyncStream<BackupVersionID>
    /// The continuation of `adoptions`.
    private let adoptionContinuation: AsyncStream<BackupVersionID>.Continuation

    /// A double with nothing recorded.
    init() {
        (restores, restoreContinuation) = AsyncStream.makeStream(of: BackupVersionID.self)
        (adoptions, adoptionContinuation) = AsyncStream.makeStream(of: BackupVersionID.self)
    }

    /// Records the version as `e2ee.readBackupVersion` would after it changed: known, its auth data, and the
    /// generation one higher.
    func adopt(_ version: AdoptedBackupVersion, in txn: inout WriteTransaction) throws(StoreFailure) {
        calls.withLock { $0.append(.adopted(version.version)) }
        try BackupRows.record(version: version.version, authData: version.authData, in: &txn)
        adoptionContinuation.yield(version.version)
    }

    /// Records the request; as the real restart does, the version's earlier rows are dropped and `restore_progress`
    /// gets one pending room, which `finishRestore` completes.
    func startRestore(of version: BackupVersionID, in txn: inout WriteTransaction) throws(StoreFailure) {
        calls.withLock { $0.append(.restoreStarted(version)) }
        try txn.execute(BackupRowStatement.dropRestore, .version(version.rawValue), effect: .bookkeeping)
        try txn.execute(BackupRowStatement.pendingRestore, .version(version.rawValue), effect: .bookkeeping)
        restoreContinuation.yield(version)
    }

    /// Every call so far.
    var recorded: [BackupJobCall] {
        calls.withLock { $0 }
    }
}

/// One request of an operation to the backup jobs.
enum BackupJobCall: Sendable, Equatable {
    /// `adopt(version)`.
    case adopted(BackupVersionID)
    /// `startRestore(version)`.
    case restoreStarted(BackupVersionID)
}

/// The rows of the backup jobs, written as they would write them.
enum BackupRows {
    /// `backup_state` names `version` with `authData`, one generation higher (inserted at generation 1).
    static func record(version: BackupVersionID, authData: JSONObject, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            BackupRowStatement.known, .versionAndAuthData(version.rawValue, JSONValue.object(authData).encoded()), effect: .bookkeeping)
    }

    /// `backup_state` says the server has no backup.
    static func recordAbsent(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(BackupRowStatement.absent, .none, effect: .bookkeeping)
    }

    /// A restore of `version` that finished before anything asked for one: one room, done.
    static func recordFinishedRestore(of version: BackupVersionID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(BackupRowStatement.pendingRestore, .version(version.rawValue), effect: .bookkeeping)
        try txn.execute(BackupRowStatement.finishRestore, .version(version.rawValue), effect: .bookkeeping)
    }

    /// Every pending restore room of `version` is done.
    static func finishRestore(of version: BackupVersionID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(BackupRowStatement.finishRestore, .version(version.rawValue), effect: .bookkeeping)
    }

    /// Every stored session is in the current version, as a drained `e2ee.backupUpload` leaves them.
    static func markAllUploaded(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(BackupRowStatement.uploaded, .none, effect: .bookkeeping)
    }

    /// `count` sessions of `room` named `session000000` onwards, the names the identity driver's `upload_backup_keys`
    /// gives the keys it uploads, stored and marked as held by the current version, as a drained `e2ee.backupUpload`
    /// leaves the sessions it uploaded (or the restore leaves the ones it stored from that version). The rows are
    /// complete except for a ratchet nothing opens: the keys-held check (C73) reads only the marks.
    static func plantUploadedSessions(_ count: Int64, of room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let nid = try txn.intern(room)
        try txn.execute(BackupRowStatement.plantUploaded, .countAndRoom(count, nid), effect: .bookkeeping)
    }
}

/// The double's statements.
enum BackupRowStatement: StoreStatement {
    /// Upserts a known version.
    case known
    /// Upserts a confirmed absence.
    case absent
    /// Drops a version's restore rows.
    case dropRestore
    /// Inserts one pending restore room.
    case pendingRestore
    /// Finishes a version's restore.
    case finishRestore
    /// Marks every session uploaded.
    case uploaded
    /// Plants sessions held by the current version.
    case plantUploaded

    /// The bindings: version and auth data, a version, a count and a room, or none.
    typealias Bindings = BackupRowBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .known:
            """
            INSERT INTO backup_state (id, version, read_state, auth_data, trust, generation, preference)
            VALUES (1, ?1, 2, ?2, 1, 1, 1)
            ON CONFLICT (id) DO UPDATE SET version = excluded.version, read_state = 2, auth_data = excluded.auth_data,
              generation = backup_state.generation + 1
            """
        case .absent:
            """
            INSERT INTO backup_state (id, version, read_state, auth_data, trust, generation, preference) VALUES (1, NULL, 3, NULL, 1, 1, 1)
            ON CONFLICT (id) DO UPDATE SET version = NULL, read_state = 3, auth_data = NULL
            """
        case .dropRestore:
            "DELETE FROM restore_progress WHERE version = ?1"
        case .pendingRestore:
            "INSERT OR IGNORE INTO restore_progress (version, room_nid, state, imported, rejected) VALUES (?1, 1, 1, 0, 0)"
        case .finishRestore:
            "UPDATE restore_progress SET state = 2 WHERE version = ?1"
        case .uploaded:
            "UPDATE inbound_megolm SET backed_up_gen = (SELECT generation FROM backup_state WHERE id = 1)"
        case .plantUploaded:
            """
            WITH RECURSIVE n(i) AS (SELECT 0 WHERE ?1 > 0 UNION ALL SELECT i + 1 FROM n WHERE i + 1 < ?1)
            INSERT INTO inbound_megolm
              (session_id, room_nid, sender_curve, sender_user_nid, claimed_ed25519, signing_key, first_index, ratchet, capability,
               provenance, provenance_ref, shared_history, backed_up_gen, row_version)
            SELECT printf('session%06d', i), ?2, zeroblob(32), 1, zeroblob(32), zeroblob(32), 0, zeroblob(64), 2, 2, X'7B7D', 2,
                   (SELECT generation FROM backup_state WHERE id = 1), 1
            FROM n
            """
        }
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// What the double's statements bind.
enum BackupRowBindings: SQLBindable {
    /// No parameters.
    case none
    /// A version.
    case version(String)
    /// A version and its auth data.
    case versionAndAuthData(String, [UInt8])
    /// A session count and the room the sessions belong to.
    case countAndRoom(Int64, RoomNid)

    /// Binds the parameters in order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .none:
            break
        case .version(let version):
            try version.bind(to: &cursor)
        case .versionAndAuthData(let version, let authData):
            try version.bind(to: &cursor)
            try authData.bind(to: &cursor)
        case .countAndRoom(let count, let room):
            try count.bind(to: &cursor)
            try room.bind(to: &cursor)
        }
    }
}
