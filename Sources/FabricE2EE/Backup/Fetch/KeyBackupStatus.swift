package import FabricCore
package import FabricStore
internal import FabricWork

/// The key backup's answer for one session, read inside the decryption service's transaction (EI 1.20, 1.22,
/// 1.27; `SessionBackupStatus`): the source behind `awaitingBackup`, `backupCopyUnusable` and the decision
/// whether a key request helps.
///
/// | State | Answer |
/// |-------|--------|
/// | An event of the session records the backup's copy as unusable | `copyUnusable` |
/// | No known version, backup disabled by preference, or no held key that opens the version | `noUsableBackup` |
/// | The full restore has not reached the session's room, or an on-demand fetch of it is outstanding | `fetchPending` |
/// | Otherwise (the restore passed the room without it, the fetch answered without it) | `noUsableBackup` |
///
/// Every answer is computed from the store alone, so a re-applied batch sees the same values.
///
/// ```swift
/// let sources = DecryptionSources(events: dc, membership: facts, relevance: ledger, backup: KeyBackupStatus())
/// ```
package struct KeyBackupStatus: SessionBackupStatus {
    /// The status source.
    package init() {}

    /// The backup's state for `session` of `room`.
    package func status(of session: MegolmSessionId, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure)
        -> BackupForSession
    {
        if let failure = try unusableCopy(of: session, in: txn) {
            return .copyUnusable(failure)
        }
        let state = try BackupStateStore.current(in: txn)
        guard let version = state.known, state.preference != .disabled, try BackupKeys.openingKey(for: version, in: txn) != nil else {
            return .noUsableBackup
        }
        if case .interned(let nid) = try txn.lookup(room) {
            switch try RestoreProgressStore.state(of: nid, version: version.version, in: txn) {
            case .pending: return .fetchPending
            case .none where !(try RestoreProgressStore.isSeeded(version.version, in: txn)): return .fetchPending
            case .none, .done, .failed: break
            }
        }
        guard try txn.query(LiveFetchProbe.probe, BackupFetches.key(for: session).bytes).first ?? 0 > 0 else {
            return .noUsableBackup
        }
        return .fetchPending
    }

    /// The failure recorded for the backup's copy of `session`, if one was.
    private func unusableCopy(of session: MegolmSessionId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> BackupImportFailure? {
        guard let detail = try txn.query(UnusableProbe.probe, session.rawValue).first else {
            return nil
        }
        guard detail.count == 1, let byte = detail.first, let failure = BackupImportFailure(rawValue: Int64(byte)) else {
            throw .corruptRow(RowLocation(module: .e2ee, column: "undecryptable.reason_detail", defect: .outOfRange))
        }
        return failure
    }
}

/// The detail of one event of a session recorded as `backupCopyUnusable` (reason 6).
private enum UnusableProbe: StoreQuery {
    /// The probe.
    case probe

    /// The session.
    typealias Bindings = String
    /// The stored failure code.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT reason_detail FROM undecryptable WHERE session_id = ? AND reason = 6 LIMIT 1" }

    /// Runs per undecryptable event.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Whether a fetch of the session is live and has not been answered yet.
private enum LiveFetchProbe: StoreQuery {
    /// The probe.
    case probe

    /// The fetch's idempotency key.
    typealias Bindings = [UInt8]
    /// 1 when live.
    typealias Row = Int64

    /// The SQL; the partial index `intent_live_key` serves the key among live rows.
    var sql: StaticString {
        """
        SELECT count(*) FROM intent
        WHERE idempotency_key = ? AND state NOT IN (5, 6) AND state IN (1, 2, 3) AND step = 'fetch'
        """
    }

    /// Runs per undecryptable event.
    var heat: StatementHeat { .hot }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
