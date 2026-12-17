package import FabricCore
package import FabricE2EE
internal import FabricProtocol
package import FabricStore
internal import os

/// Persistence of the sticky encryption state in `room_encryption` (DC 3.2, 9.4): an absent row is
/// `unknown`, state 1 is `unencrypted`, state 2 is `encrypted` and never changes back.
///
/// Every source of an observation (a state key written by a sync, a valid event in a timeline, a snapshot
/// without the key, a redaction, the state endpoint's answer, Fabric's own room creation) goes through
/// `observe`, which reads the row, applies `RoomEncryption.observing(_:)` and writes the result in the same
/// transaction, so the stored value only ever takes the transitions of DC 9.4. A room the account expects encrypted
/// (`ExpectedEncryption`) is never confirmed unencrypted, by any source.
///
/// ```swift
/// let change = try RoomEncryptionStore.observe(.confirmedAbsent(ref), room: room, nid: nid, in: &txn)
/// if case .changed(_, .encrypted(_, .encryptionStateMissingOrInvalid)) = change { ... }   // warn
/// ```
package enum RoomEncryptionStore {
    /// The room's encryption in this transaction or snapshot.
    package static func encryption<T: ReadableTransaction & ~Copyable>(of room: RoomNid, in txn: borrowing T)
        throws(StoreFailure) -> RoomEncryption
    {
        try txn.query(RoomMetaSQL.encryption, Parameters(room)).first.map { row throws(StoreFailure) in try decode(row) }
            ?? .unknown
    }

    /// Applies one observation and persists the result.
    ///
    /// `evidence` names the source of a valid event, recorded as `confirmed_by` when the room becomes
    /// encrypted. An encrypted room that sees an event with another algorithm keeps its first settings and the
    /// conflict is logged, never applied (DC 9.4).
    @discardableResult
    package static func observe(
        _ observation: EncryptionObservation, evidence: EncryptionEvidence, room: RoomId, nid: RoomNid,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> EncryptionChange {
        let row = try txn.query(RoomMetaSQL.encryption, Parameters(nid)).first
        let current = try row.map { stored throws(StoreFailure) in try decode(stored) } ?? .unknown
        if case .confirmedAbsent = observation, try ExpectedEncryption.isExpected(nid, in: txn) {
            switch current {
            case .unknown, .unencrypted:
                // A room the account created encrypted or was invited to encrypted: a source without its event shows a
                // creation still in progress, or a server that dropped it; either way it never makes the room plaintext.
                return .unchanged(current)
            case .encrypted:
                break
            }
        }
        let next = current.observing(observation)
        if case .encrypted(let settings, _) = current, case .validEvent(let seen) = observation, seen.algorithm != settings.algorithm {
            Log.sync.notice(
                "m.room.encryption with another algorithm ignored in \(room.rawValue, privacy: .private(mask: .hash)); the first settings stay"
            )
        }
        guard next != current else {
            return .unchanged(current)
        }
        try persist(next, keeping: row, evidence: evidence, room: room, nid: nid, in: &txn)
        return .changed(from: current, to: next)
    }

    /// Writes `value`: deletes the row for `unknown`, keeps the stored evidence when an encrypted room only
    /// records a downgrade. The rotation limits written for an encrypted room are its settings', which
    /// `observing(_:)` takes from the event that moved the room into `encrypted` and never replaces.
    private static func persist(
        _ value: RoomEncryption, keeping row: EncryptionRow?, evidence: EncryptionEvidence, room: RoomId, nid: RoomNid,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let effect = StatementEffect.changes([.roomState: [.room(room)]])
        switch value {
        case .unknown:
            try txn.execute(RoomMetaSQL.deleteEncryption, Parameters(nid), effect: effect)
        case .unencrypted(let confirmation):
            try txn.execute(
                RoomMetaSQL.upsertEncryption,
                Parameters(nid, RoomEncryptionState.unencrypted, confirmation.evidence, confirmation.commit, String?.none, EventNid?.none,
                    DowngradeObservation.none, Int64?.none, Int64?.none),
                effect: effect)
        case .encrypted(let settings, let downgrade):
            let recorded = try encryptedEvidence(row: row, observed: evidence, in: txn)
            try txn.execute(
                RoomMetaSQL.upsertEncryption,
                Parameters(
                    nid, RoomEncryptionState.encrypted, recorded.evidence, recorded.commit, Optional(settings.algorithm.wireValue),
                    Optional(settings.event), downgrade, settings.rotation.period.stored, settings.rotation.messages.stored),
                effect: effect)
        }
    }

    /// The evidence an encrypted row records: the stored one when the room was already encrypted, else the
    /// observation's in this commit.
    private static func encryptedEvidence(row: EncryptionRow?, observed: EncryptionEvidence, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> SnapshotRef
    {
        if let row, case .encrypted = row.state {
            return SnapshotRef(evidence: row.evidence, commit: row.commit)
        }
        return SnapshotRef(evidence: observed, commit: try PendingCommit.read(in: txn))
    }

    /// The domain value of a stored row; an encrypted row without its algorithm or event is `corruptRow`.
    ///
    /// The rotation limits come from the row's own columns, never from the settings event's current bytes: a
    /// redaction strips that event's content (DC 8.7) and must only record the downgrade (DC 9.4).
    private static func decode(_ row: EncryptionRow) throws(StoreFailure) -> RoomEncryption {
        switch row.state {
        case .unencrypted:
            return .unencrypted(confirmedBy: SnapshotRef(evidence: row.evidence, commit: row.commit))
        case .encrypted:
            guard let algorithm = row.algorithm, let event = row.settingsEvent else {
                throw .corruptRow(RowLocation(module: .sync, column: "algorithm", defect: .outOfRange))
            }
            return .encrypted(
                EncryptionSettings(algorithm: EncryptionAlgorithm(wireValue: algorithm), rotation: row.rotation, event: event),
                downgrade: row.downgrade)
        }
    }
}

/// The commit the running write transaction will commit as.
enum PendingCommit {
    /// `commit_seq + 1`, read inside the transaction.
    static func read(in txn: borrowing WriteTransaction) throws(StoreFailure) -> CommitSeq {
        guard let row = try txn.query(RoomStateSQL.nextPendingCommit, NoBindings()).first else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "store_meta has no row"))
        }
        return row.commit
    }
}
