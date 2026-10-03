package import FabricCore
package import FabricCrypto
package import FabricStore

/// The repository of `olm_session` (EI 1.5, 1.15): every Olm session with its sealed ratchet state, its
/// peer, who created it, and the commit that last used it.
///
/// A write whose state advanced a sending chain (an encryption, including key shares, forwards, secret
/// sends and verification messages) or created a session to send advances the custody watermark (EI 1.7);
/// a write after a decryption or for a session created from a peer's pre-key message does not. A write
/// after a decryption also records the transaction's commit as the session's last use, which selects the
/// session for sending (S10).
///
/// ```swift
/// let encryption = try Olm.encrypt(stored.state, payload)
/// let watermark = try OlmSessionStore.storeEncrypted(encryption.successor, in: &txn)
/// // the ciphertext is committed with `watermark` in this transaction and released only after it
/// ```
package enum OlmSessionStore {
    /// The session with `id`.
    package static func session<Source: CryptoStateSource & ~Copyable>(
        _ id: OlmSessionId, in source: borrowing Source
    ) throws(StoreFailure) -> OlmSessionLookup {
        guard let row = try source.query(SessionByIdQuery.read, id.value).first else {
            return .confirmedAbsent
        }
        return .found(try stored(row, in: source))
    }

    /// Every session with the peer whose identity key is `peer`, most recently used first: the first is the
    /// one to send with (S10).
    package static func sessions<Source: CryptoStateSource & ~Copyable>(
        with peer: Curve25519PublicKey, in source: borrowing Source
    ) throws(StoreFailure) -> [StoredOlmSession] {
        try source.query(SessionsByPeerQuery.read, peer.bytes).map { row throws(StoreFailure) in
            try stored(row, in: source)
        }
    }

    /// Stores a session created here to send to `peer`, and advances the custody watermark.
    package static func insertOutbound(
        _ session: OlmSessionState, peer: Curve25519PublicKey, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> CustodyWatermark {
        try insert(session, peer: peer, origin: .outbound, in: &txn)
        return try IdentityBindingStore.advanceWatermark(in: &txn)
    }

    /// Stores a session created from `peer`'s pre-key message; the caller removes the one-time key it used in
    /// the same transaction (V9).
    package static func insertInbound(
        _ session: OlmSessionState, peer: Curve25519PublicKey, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try insert(session, peer: peer, origin: .inbound, in: &txn)
    }

    /// Stores the successor of an encryption and advances the custody watermark; the ciphertext may leave
    /// the process only after this transaction commits and the mirror reached the returned watermark (E2).
    package static func storeEncrypted(
        _ successor: OlmSessionState, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> CustodyWatermark {
        try update(successor, statement: .encrypted, in: &txn)
        return try IdentityBindingStore.advanceWatermark(in: &txn)
    }

    /// Stores the successor of a decryption and records this commit as the session's last use (S10).
    package static func storeDecrypted(_ successor: OlmSessionState, in txn: inout WriteTransaction) throws(StoreFailure) {
        try update(successor, statement: .decrypted, in: &txn)
    }

    /// Where the sealed state of session `id` lives.
    package static func stateLocation(of id: OlmSessionId) -> SealedLocation {
        SealedLocation(table: "olm_session", column: "state", rowKey: RowKey.text(id.value))
    }

    /// Inserts a session with row version 1 and this commit as its last use.
    private static func insert(
        _ session: OlmSessionState, peer: Curve25519PublicKey, origin: OlmOrigin, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let sealed = try CryptoStateCodec.seal(session, at: stateLocation(of: session.sessionId), in: txn)
        try txn.execute(
            SessionInsert.insert, Parameters(session.sessionId.value, peer.bytes, sealed, origin), effect: .bookkeeping)
    }

    /// Replaces a stored session's state; the session must exist in this transaction.
    private static func update(
        _ successor: OlmSessionState, statement: SessionUpdate, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let id = successor.sessionId
        guard !(try txn.query(SessionVersionQuery.read, id.value)).isEmpty else {
            throw missingRow("olm_session")
        }
        let sealed = try CryptoStateCodec.seal(successor, at: stateLocation(of: id), in: txn)
        try txn.execute(statement, Parameters(sealed, id.value), effect: .bookkeeping)
    }

    /// Opens a row's state and checks it belongs to the row.
    private static func stored<Source: CryptoStateSource & ~Copyable>(
        _ row: SessionRow, in source: borrowing Source
    ) throws(StoreFailure) -> StoredOlmSession {
        let location = SealedLocation(table: "olm_session", column: "state", rowKey: RowKey.text(row.sessionId))
        let state = try CryptoStateCodec.open(row.state, as: OlmSessionState.self, at: location, in: source)
        guard state.sessionId.value == row.sessionId else {
            throw location.corrupt()
        }
        return StoredOlmSession(
            state: state, peer: row.peer, origin: row.origin, lastUsed: row.lastUsed, rowVersion: row.rowVersion)
    }
}

/// What a transaction knows about one Olm session.
package enum OlmSessionLookup: Sendable {
    /// The store holds the session.
    case found(StoredOlmSession)
    /// The store holds no session with that ID.
    case confirmedAbsent
}

/// An Olm session as stored. Unloggable: it holds the ratchet.
package struct StoredOlmSession: Sendable, CustomReflectable {
    /// The ratchet state; its session ID is the row's.
    package let state: OlmSessionState
    /// The peer's identity key.
    package let peer: Curve25519PublicKey
    /// Who created the session.
    package let origin: OlmOrigin
    /// The commit of creation or of the last successful decryption.
    package let lastUsed: CommitSeq
    /// The row version, +1 on every state write.
    package let rowVersion: RowVersion

    /// The session ID.
    package var sessionId: OlmSessionId { state.sessionId }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// One `olm_session` row with the state still sealed.
private struct SessionRow: SQLRowDecodable, Sendable {
    /// `session_id`.
    let sessionId: String
    /// `peer_curve`.
    let peer: Curve25519PublicKey
    /// `state`.
    let state: SealedBlob
    /// `origin`.
    let origin: OlmOrigin
    /// `last_used_seq`.
    let lastUsed: CommitSeq
    /// `row_version`.
    let rowVersion: RowVersion

    /// Decodes `session_id, peer_curve, state, origin, last_used_seq, row_version`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sessionId = try row.text(0)
        peer = try row.curve25519(1)
        state = try row.sealed(2)
        origin = try row.code(OlmOrigin.self, 3)
        lastUsed = try row.commitSeq(4)
        rowVersion = try row.rowVersion(5)
    }
}

/// Reads one session.
private enum SessionByIdQuery: StoreQuery {
    /// The read.
    case read

    /// The session ID text.
    typealias Bindings = String
    /// The row.
    typealias Row = SessionRow

    /// The SQL.
    var sql: StaticString {
        "SELECT session_id, peer_curve, state, origin, last_used_seq, row_version FROM olm_session WHERE session_id = ?"
    }

    /// Runs per to-device message.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads a peer's sessions, most recently used first.
private enum SessionsByPeerQuery: StoreQuery {
    /// The read.
    case read

    /// The peer identity key bytes.
    typealias Bindings = [UInt8]
    /// The rows.
    typealias Row = SessionRow

    /// The SQL; the session ID breaks ties so the order is total.
    var sql: StaticString {
        """
        SELECT session_id, peer_curve, state, origin, last_used_seq, row_version FROM olm_session
        WHERE peer_curve = ? ORDER BY last_used_seq DESC, session_id
        """
    }

    /// Runs per to-device message and per recipient device of a share.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads whether a session exists, without opening its state.
private enum SessionVersionQuery: StoreQuery {
    /// The read.
    case read

    /// The session ID text.
    typealias Bindings = String
    /// The row version.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT row_version FROM olm_session WHERE session_id = ?" }

    /// Runs per encryption and decryption.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Inserts a session.
private enum SessionInsert: StoreStatement {
    /// The insert, with this commit as the last use and row version 1.
    case insert

    /// Session ID, peer identity key, sealed state and origin.
    typealias Bindings = Parameters<String, [UInt8], SealedBlob, OlmOrigin>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO olm_session (session_id, peer_curve, state, origin, last_used_seq, row_version)
        VALUES (?, ?, ?, ?, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1), 1)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Replaces a session's state.
private enum SessionUpdate: StoreStatement {
    /// After an encryption: the last use is unchanged.
    case encrypted
    /// After a decryption: this commit becomes the last use.
    case decrypted

    /// Sealed state and session ID.
    typealias Bindings = Parameters<SealedBlob, String>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .encrypted:
            "UPDATE olm_session SET state = ?1, row_version = row_version + 1 WHERE session_id = ?2"
        case .decrypted:
            """
            UPDATE olm_session
            SET state = ?1, row_version = row_version + 1,
                last_used_seq = (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
            WHERE session_id = ?2
            """
        }
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
