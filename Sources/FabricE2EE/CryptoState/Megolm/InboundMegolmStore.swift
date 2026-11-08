package import FabricCrypto
package import FabricStore

/// The repository of `inbound_megolm` (EI 1.5, 1.21): one row per Megolm session this device can decrypt,
/// with the sealed ratchet of its best copy, the sender as established by the delivering channel, and the
/// provenance its authenticity derives from.
///
/// Inbound writes never advance the custody watermark: a rolled-back receiver can still decrypt, and the
/// dangerous effects of rollback are outbound (EI 1.7). The merge rules of EI 1.21 (lowest first index wins
/// when it connects, provenance only upgrades) are the caller's; this repository stores their outcome. The
/// sealed ratchet's row key is the unique `session_id`, which is known before SQLite assigns `session_nid`.
///
/// ```swift
/// switch try InboundMegolmStore.session(id, in: txn) {
/// case .confirmedAbsent: _ = try InboundMegolmStore.insert(copy, in: &txn)
/// case .found(let stored): ... // merge per EI 1.21
/// }
/// ```
package enum InboundMegolmStore {
    /// The session with `id`.
    package static func session<Source: CryptoStateSource & ~Copyable>(
        _ id: FabricCrypto.MegolmSessionId, in source: borrowing Source
    ) throws(StoreFailure) -> InboundSessionLookup {
        guard let row = try source.query(InboundByIdQuery.read, id.value).first else {
            return .confirmedAbsent
        }
        let location = ratchetLocation(of: id)
        let state = try CryptoStateCodec.open(row.ratchet, as: MegolmInboundState.self, at: location, in: source)
        guard state.signingKey == row.signingKey, state.firstKnownIndex.value == row.firstIndex,
            state.sessionId == id
        else {
            throw location.corrupt()
        }
        return .found(
            StoredInboundSession(
                nid: row.nid, room: row.room, sender: row.sender, state: state, capability: row.capability,
                provenance: row.provenance, sharedHistory: row.sharedHistory, backup: row.backup,
                rowVersion: row.rowVersion))
    }

    /// Stores the first copy of a session and returns its internal number; a second row for the same
    /// session ID is a constraint failure (the caller merges into the existing row instead). The new row is one more
    /// key no backup holds, so the commit changes `keyBackup` (the settings' count of keys left, 3.14.12).
    package static func insert(_ copy: NewInboundSession, in txn: inout WriteTransaction) throws(StoreFailure)
        -> InboundSessionNid
    {
        let id = copy.state.sessionId
        let ratchet = try CryptoStateCodec.seal(copy.state, at: ratchetLocation(of: id), in: txn)
        try txn.execute(
            InboundInsert.insert,
            Parameters(
                id.value, copy.room, copy.sender.curve.bytes, copy.sender.user, copy.sender.claimedEd25519.bytes,
                copy.state.signingKey.bytes, Int64(copy.state.firstKnownIndex.value), ratchet, copy.provenance.kind,
                copy.provenance.payload.bytes, copy.sharedHistory),
            effect: Self.backupPending)
        guard let raw = try txn.query(InboundNidQuery.read, id.value).first else {
            throw missingRow("inbound_megolm")
        }
        do {
            return try InboundSessionNid(raw)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "e2ee.inbound_megolm.session_nid \(raw)"))
        }
    }

    /// Replaces the stored ratchet with a copy that starts earlier and connects to it (EI 1.21): the new
    /// first index, the capability of the copy that gave it, and no backup holding it yet (so, as an insert, the
    /// commit changes `keyBackup`). The copy must be of the same session (same signing key) and the row must exist.
    package static func replaceRatchet(
        _ copy: MegolmInboundState, capability: SessionProvenanceKind, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let id = copy.sessionId
        guard let signingKey = try txn.query(InboundSigningKeyQuery.read, id.value).first else {
            throw missingRow("inbound_megolm")
        }
        guard signingKey == copy.signingKey.bytes else {
            throw .constraint(
                ConstraintName(kind: .storeInvariant, detail: "e2ee.inbound_megolm copy has another signing key"))
        }
        let ratchet = try CryptoStateCodec.seal(copy, at: ratchetLocation(of: id), in: txn)
        try txn.execute(
            RatchetUpdate.update, Parameters(ratchet, Int64(copy.firstKnownIndex.value), capability, id.value),
            effect: Self.backupPending)
    }

    /// The change of a write that leaves a session for the backup to upload: the account's backup progress.
    private static let backupPending = StatementEffect.changes([.keyBackup: [.account]])

    /// Records a more authentic provenance for a session (EI 1.21: it upgrades, never downgrades; the caller
    /// decides). A session the store does not hold changes nothing.
    package static func upgradeProvenance(
        _ id: FabricCrypto.MegolmSessionId, to provenance: StoredProvenance, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(
            ProvenanceUpdate.update, Parameters(provenance.kind, provenance.payload.bytes, id.value), effect: .bookkeeping)
    }

    /// Where the sealed ratchet of session `id` lives.
    package static func ratchetLocation(of id: FabricCrypto.MegolmSessionId) -> SealedLocation {
        SealedLocation(table: "inbound_megolm", column: "ratchet", rowKey: RowKey.text(id.value))
    }
}

/// What a transaction knows about one inbound Megolm session.
package enum InboundSessionLookup: Sendable {
    /// The store holds the session.
    case found(StoredInboundSession)
    /// The store holds no session with that ID.
    case confirmedAbsent
}

/// An inbound Megolm session as stored. Unloggable: it holds the ratchet.
package struct StoredInboundSession: Sendable, CustomReflectable {
    /// The internal number keying `megolm_index_use`.
    package let nid: InboundSessionNid
    /// The room the session belongs to.
    package let room: RoomNid
    /// The creating device as the delivering channel established it.
    package let sender: InboundSender
    /// The best copy's ratchet at its first known index; its signing key is the row's.
    package let state: MegolmInboundState
    /// The provenance kind of the copy that gave the first index.
    package let capability: SessionProvenanceKind
    /// The most authentic provenance seen.
    package let provenance: StoredProvenance
    /// Whether the keys may be shared with later joiners.
    package let sharedHistory: SharedHistory
    /// Whether a backup holds this copy.
    package let backup: BackupMark
    /// The row version, +1 on every state write.
    package let rowVersion: RowVersion

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The first copy of a session to store. Unloggable: it holds the ratchet.
package struct NewInboundSession: Sendable, CustomReflectable {
    /// The copy's ratchet.
    package let state: MegolmInboundState
    /// The room the session belongs to.
    package let room: RoomNid
    /// The creating device as the delivering channel established it.
    package let sender: InboundSender
    /// Where the copy came from; also its capability.
    package let provenance: StoredProvenance
    /// Whether the keys may be shared with later joiners.
    package let sharedHistory: SharedHistory

    /// A copy from its parts.
    package init(
        state: MegolmInboundState, room: RoomNid, sender: InboundSender, provenance: StoredProvenance,
        sharedHistory: SharedHistory
    ) {
        self.state = state
        self.room = room
        self.sender = sender
        self.provenance = provenance
        self.sharedHistory = sharedHistory
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The device that created a session, as the delivering channel established it (EI 1.21, E4).
package struct InboundSender: Sendable, Hashable {
    /// The creating device's identity key.
    package let curve: Curve25519PublicKey
    /// The owner of that device.
    package let user: UserNid
    /// The Ed25519 key the sender claimed.
    package let claimedEd25519: Ed25519PublicKey

    /// A sender from its parts.
    package init(curve: Curve25519PublicKey, user: UserNid, claimedEd25519: Ed25519PublicKey) {
        self.curve = curve
        self.user = user
        self.claimedEd25519 = claimedEd25519
    }
}

/// A provenance as stored: its kind (`provenance`, `capability`) and the encoded payload of the case
/// (`provenance_ref`: device, forwarder, backup version or inviter), which `SessionProvenance`'s owner
/// encodes and decodes.
package struct StoredProvenance: Sendable, Hashable {
    /// The case.
    package let kind: SessionProvenanceKind
    /// The encoded payload of the case.
    package let payload: ProvenancePayload

    /// A provenance from its parts.
    package init(kind: SessionProvenanceKind, payload: ProvenancePayload) {
        self.kind = kind
        self.payload = payload
    }
}

/// The encoded payload of a `SessionProvenance` case (`inbound_megolm.provenance_ref`).
package struct ProvenancePayload: Sendable, Hashable {
    /// The encoded bytes.
    package let bytes: [UInt8]

    /// A payload of `bytes`.
    package init(bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// Whether a backup holds a copy (`inbound_megolm.backed_up_gen`, EI 1.27).
package enum BackupMark: Sendable, Hashable {
    /// Never uploaded, or reset when a better copy replaced it.
    case notUploaded
    /// Uploaded to the backup of this generation.
    case uploaded(generation: Int64)
}

/// `inbound_megolm.session_nid`: the internal, never reused number of an inbound session.
package struct InboundSessionNid: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The rowid.
    package let value: Int64

    /// Validates a rowid read from storage.
    package init(_ value: Int64) throws(InternedIDError) {
        guard value > 0 else {
            throw .notPositive(value)
        }
        self.value = value
    }

    /// Orders by rowid.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.value < rhs.value }

    /// `session#n`; numbers reveal nothing and log `.public`.
    package var description: String { "session#\(value)" }
}

/// One `inbound_megolm` row with the ratchet still sealed.
private struct InboundRow: SQLRowDecodable, Sendable {
    /// `session_nid`.
    let nid: InboundSessionNid
    /// `room_nid`.
    let room: RoomNid
    /// `sender_curve`, `sender_user_nid`, `claimed_ed25519`.
    let sender: InboundSender
    /// `signing_key`.
    let signingKey: Ed25519PublicKey
    /// `first_index`.
    let firstIndex: UInt32
    /// `ratchet`.
    let ratchet: SealedBlob
    /// `capability`.
    let capability: SessionProvenanceKind
    /// `provenance`, `provenance_ref`.
    let provenance: StoredProvenance
    /// `shared_history`.
    let sharedHistory: SharedHistory
    /// `backed_up_gen`.
    let backup: BackupMark
    /// `row_version`.
    let rowVersion: RowVersion

    /// Decodes the columns of `InboundByIdQuery` in order.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawNid = try row.int64(0)
        do {
            nid = try InboundSessionNid(rawNid)
        } catch {
            throw row.failure(0, .outOfRange)
        }
        room = try row.roomNid(1)
        sender = InboundSender(curve: try row.curve25519(2), user: try row.userNid(3), claimedEd25519: try row.ed25519(4))
        signingKey = try row.ed25519(5)
        let rawIndex = try row.int64(6)
        guard let index = UInt32(exactly: rawIndex) else {
            throw row.failure(6, .outOfRange)
        }
        firstIndex = index
        ratchet = try row.sealed(7)
        capability = try row.code(SessionProvenanceKind.self, 8)
        provenance = StoredProvenance(
            kind: try row.code(SessionProvenanceKind.self, 9), payload: ProvenancePayload(bytes: try row.blob(10)))
        sharedHistory = try row.code(SharedHistory.self, 11)
        backup = try row.optionalInt64(12).map { .uploaded(generation: $0) } ?? .notUploaded
        rowVersion = try row.rowVersion(13)
    }
}

/// Reads one session.
private enum InboundByIdQuery: StoreQuery {
    /// The read.
    case read

    /// The session ID text.
    typealias Bindings = String
    /// The row.
    typealias Row = InboundRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT session_nid, room_nid, sender_curve, sender_user_nid, claimed_ed25519, signing_key, first_index,
               ratchet, capability, provenance, provenance_ref, shared_history, backed_up_gen, row_version
        FROM inbound_megolm WHERE session_id = ?
        """
    }

    /// Runs per encrypted event.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads a session's internal number.
private enum InboundNidQuery: StoreQuery {
    /// The read.
    case read

    /// The session ID text.
    typealias Bindings = String
    /// The rowid.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT session_nid FROM inbound_megolm WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads a session's signing key, without opening its ratchet.
private enum InboundSigningKeyQuery: StoreQuery {
    /// The read.
    case read

    /// The session ID text.
    typealias Bindings = String
    /// The key bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT signing_key FROM inbound_megolm WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Inserts the first copy of a session: capability equals provenance, no backup, row version 1.
private enum InboundInsert: StoreStatement {
    /// The insert.
    case insert

    /// Session ID, room, sender curve, sender user, claimed key, signing key, first index, sealed ratchet,
    /// provenance kind, provenance payload, shared history.
    typealias Bindings = Parameters<
        String, RoomNid, [UInt8], UserNid, [UInt8], [UInt8], Int64, SealedBlob, SessionProvenanceKind, [UInt8],
        SharedHistory
    >

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO inbound_megolm
          (session_id, room_nid, sender_curve, sender_user_nid, claimed_ed25519, signing_key, first_index, ratchet,
           capability, provenance, provenance_ref, shared_history, backed_up_gen, row_version)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?9, ?10, ?11, NULL, 1)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Replaces a session's ratchet with an earlier, connecting copy.
private enum RatchetUpdate: StoreStatement {
    /// The update.
    case update

    /// Sealed ratchet, first index, capability and session ID.
    typealias Bindings = Parameters<SealedBlob, Int64, SessionProvenanceKind, String>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE inbound_megolm
        SET ratchet = ?1, first_index = ?2, capability = ?3, backed_up_gen = NULL, row_version = row_version + 1
        WHERE session_id = ?4
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Records a session's provenance.
private enum ProvenanceUpdate: StoreStatement {
    /// The update.
    case update

    /// Provenance kind, payload and session ID.
    typealias Bindings = Parameters<SessionProvenanceKind, [UInt8], String>

    /// The SQL.
    var sql: StaticString {
        "UPDATE inbound_megolm SET provenance = ?1, provenance_ref = ?2 WHERE session_id = ?3"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
