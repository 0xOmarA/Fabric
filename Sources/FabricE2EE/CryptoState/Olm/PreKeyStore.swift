package import FabricCore
package import FabricCrypto
package import FabricStore

/// The repository of `prekey` (EI 1.5, 1.13): one-time and fallback keys with their sealed private halves,
/// the exact signed objects that are uploaded, and their lifecycle.
///
/// ```
/// generated(batch) ──upload issued──▶ uploading(batch) ──2xx──▶ published ──pre-key message──▶ (removed)
/// published fallback ──newer fallback published──▶ superseded(at:) ──retention rule──▶ (removed)
/// ```
///
/// Inserting generated keys is one-time and fallback key generation, so it advances the custody watermark
/// (EI 1.7); the later transitions and removals produce no output and leave it alone.
///
/// ```swift
/// let watermark = try PreKeyStore.insert(generated, batch: intent, in: &txn)
/// if case .found(let key) = try PreKeyStore.key(publicKey: message.oneTimeKey, in: txn) { ... }
/// ```
package enum PreKeyStore {
    /// Stores freshly generated keys of one upload batch and advances the custody watermark; returns the
    /// watermark the batch's upload must see mirrored before it is issued.
    package static func insert(
        _ keys: [NewPreKey], batch: IntentID, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> CustodyWatermark {
        for key in keys {
            let sealed = try CryptoStateCodec.seal(key.privateKey, at: secretLocation(of: key.id), in: txn)
            try txn.execute(
                PreKeyInsert.insert,
                Parameters(key.id.text, key.kind, key.privateKey.publicKey.bytes, sealed, batch.bytes, key.signedJSON),
                effect: .bookkeeping)
        }
        return try IdentityBindingStore.advanceWatermark(in: &txn)
    }

    /// Marks the generated keys of `batch` as part of an upload that may reach the server.
    package static func markUploading(batch: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(BatchTransition.uploading, batch.bytes, effect: .bookkeeping)
    }

    /// Marks the keys of `batch` published after the server confirmed the upload; when the batch carries a
    /// fallback key, every earlier published fallback key becomes superseded at `now` (server time, EI E9).
    package static func markPublished(
        batch: IntentID, now: ServerInstant, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(FallbackSupersession.supersede, Parameters(now.milliseconds, batch.bytes), effect: .bookkeeping)
        try txn.execute(BatchTransition.published, batch.bytes, effect: .bookkeeping)
    }

    /// The key whose public half is `publicKey`, as a pre-key message names it (EI 1.15, V9).
    package static func key<Source: CryptoStateSource & ~Copyable>(
        publicKey: Curve25519PublicKey, in source: borrowing Source
    ) throws(StoreFailure) -> PreKeyLookup {
        try lookup(source.query(PreKeyByPublicKeyQuery.read, publicKey.bytes), in: source)
    }

    /// The key with `id`.
    package static func key<Source: CryptoStateSource & ~Copyable>(
        _ id: PreKeyId, in source: borrowing Source
    ) throws(StoreFailure) -> PreKeyLookup {
        try lookup(source.query(PreKeyByIdQuery.read, id.text), in: source)
    }

    /// The public facts of every key of `kind` in `state`, oldest first; private halves stay sealed.
    package static func keys<Source: CryptoStateSource & ~Copyable>(
        _ kind: PreKeyKind, state: PreKeyState, in source: borrowing Source
    ) throws(StoreFailure) -> [PreKeyRecord] {
        try source.query(PreKeyListQuery.byKindAndState, Parameters(kind, state)).map(\.record)
    }

    /// Removes a key: a one-time key in the transaction that stores the inbound session it created (V9), or
    /// a key the retention rules prune. Removing a key the store does not hold changes nothing.
    package static func remove(_ id: PreKeyId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(PreKeyDelete.delete, id.text, effect: .bookkeeping)
    }

    /// Where the sealed private half of key `id` lives.
    package static func secretLocation(of id: PreKeyId) -> SealedLocation {
        SealedLocation(table: "prekey", column: "secret", rowKey: RowKey.text(id.text))
    }

    /// The stored key of a one-row result, its private half opened.
    private static func lookup<Source: CryptoStateSource & ~Copyable>(
        _ rows: [PreKeyRow], in source: borrowing Source
    ) throws(StoreFailure) -> PreKeyLookup {
        guard let row = rows.first else {
            return .confirmedAbsent
        }
        let location = secretLocation(of: row.record.id)
        let privateKey = try CryptoStateCodec.open(row.secret, as: Curve25519PrivateKey.self, at: location, in: source)
        guard privateKey.publicKey == row.record.publicKey else {
            throw location.corrupt()
        }
        return .found(StoredPreKey(record: row.record, privateKey: privateKey))
    }
}

/// What a transaction knows about one pre-key.
package enum PreKeyLookup: Sendable {
    /// The store holds the key.
    case found(StoredPreKey)
    /// The store holds no such key (never generated, consumed or pruned).
    case confirmedAbsent
}

/// A pre-key with its private half. Unloggable: it holds the private key.
package struct StoredPreKey: Sendable, CustomReflectable {
    /// The public facts.
    package let record: PreKeyRecord
    /// The private half; its public key equals `record.publicKey`.
    package let privateKey: Curve25519PrivateKey

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The public facts of one pre-key.
package struct PreKeyRecord: Sendable, Equatable {
    /// The key ID.
    package let id: PreKeyId
    /// One-time or fallback.
    package let kind: PreKeyKind
    /// The public half.
    package let publicKey: Curve25519PublicKey
    /// Where the key stands.
    package let phase: PreKeyPhase
    /// The exact signed object bytes that are (or will be) uploaded.
    package let signedJSON: [UInt8]
    /// The commit that generated it.
    package let createdSeq: CommitSeq
}

/// Where a pre-key stands, with the data each state carries (`state`, `batch_id`, `superseded_at`).
package enum PreKeyPhase: Sendable, Equatable {
    /// Generated in `batch`, upload not issued.
    case generated(batch: IntentID)
    /// Part of `batch`'s upload, which may have reached the server.
    case uploading(batch: IntentID)
    /// Confirmed by the server.
    case published
    /// A fallback key replaced at this server instant.
    case superseded(at: ServerInstant)
}

/// A freshly generated key to store. Unloggable: it holds the private key.
package struct NewPreKey: Sendable, CustomReflectable {
    /// Its ID, from `OlmAccountStore.reserveKeyIds`.
    package let id: PreKeyId
    /// One-time or fallback.
    package let kind: PreKeyKind
    /// The private half.
    package let privateKey: Curve25519PrivateKey
    /// The exact signed object bytes to upload.
    package let signedJSON: [UInt8]

    /// A key from its parts.
    package init(id: PreKeyId, kind: PreKeyKind, privateKey: Curve25519PrivateKey, signedJSON: [UInt8]) {
        self.id = id
        self.kind = kind
        self.privateKey = privateKey
        self.signedJSON = signedJSON
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// One `prekey` row with the private half still sealed.
private struct PreKeyRow: SQLRowDecodable, Sendable {
    /// The public facts.
    let record: PreKeyRecord
    /// `secret`.
    let secret: SealedBlob

    /// Decodes `key_id, kind, public_key, state, batch_id, signed_json, superseded_at, created_seq, secret`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        record = try PreKeyRecord(row: row)
        secret = try row.sealed(8)
    }
}

/// One `prekey` row's public facts.
private struct PreKeyRecordRow: SQLRowDecodable, Sendable {
    /// The public facts.
    let record: PreKeyRecord

    /// Decodes `key_id, kind, public_key, state, batch_id, signed_json, superseded_at, created_seq`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        record = try PreKeyRecord(row: row)
    }
}

extension PreKeyRecord {
    /// Decodes the eight public columns in query order; a state whose companion column contradicts it is
    /// `corruptRow`, although the table's `CHECK`s already refuse such rows.
    fileprivate init(row: borrowing RowCursor) throws(StoreFailure) {
        let text = try row.text(0)
        do {
            id = try PreKeyId(text)
        } catch {
            throw row.failure(0, .outOfRange)
        }
        kind = try row.code(PreKeyKind.self, 1)
        publicKey = try row.curve25519(2)
        let state = try row.code(PreKeyState.self, 3)
        let rawBatch = try row.optionalBlob(4)
        signedJSON = try row.blob(5)
        let rawSuperseded = try row.optionalInt64(6)
        createdSeq = try row.commitSeq(7)
        let batch: IntentID?
        do {
            batch = try rawBatch.map { bytes throws(IdentifierLengthError) in try IntentID(bytes: bytes) }
        } catch {
            throw row.failure(4, .outOfRange)
        }
        switch (state, batch, rawSuperseded) {
        case (.generated, .some(let batch), .none): phase = .generated(batch: batch)
        case (.uploading, .some(let batch), .none): phase = .uploading(batch: batch)
        case (.published, .none, .none): phase = .published
        case (.superseded, .none, .some(let at)): phase = .superseded(at: ServerInstant(milliseconds: at))
        case (.generated, _, _), (.uploading, _, _), (.published, _, _), (.superseded, _, _):
            throw row.failure(3, .outOfRange)
        }
    }
}

/// Reads one pre-key by key ID, with its sealed private half.
private enum PreKeyByIdQuery: StoreQuery {
    /// The read.
    case read

    /// The key ID text.
    typealias Bindings = String
    /// The row.
    typealias Row = PreKeyRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT key_id, kind, public_key, state, batch_id, signed_json, superseded_at, created_seq, secret
        FROM prekey WHERE key_id = ?
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads one pre-key by public key (a pre-key message names the key by its public half), with its sealed
/// private half.
private enum PreKeyByPublicKeyQuery: StoreQuery {
    /// The read.
    case read

    /// The public key bytes.
    typealias Bindings = [UInt8]
    /// The row.
    typealias Row = PreKeyRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT key_id, kind, public_key, state, batch_id, signed_json, superseded_at, created_seq, secret
        FROM prekey WHERE public_key = ?
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Lists the public facts of the keys of one kind in one state.
private enum PreKeyListQuery: StoreQuery {
    /// By kind and state, oldest first.
    case byKindAndState

    /// Kind and state.
    typealias Bindings = Parameters<PreKeyKind, PreKeyState>
    /// The public facts.
    typealias Row = PreKeyRecordRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT key_id, kind, public_key, state, batch_id, signed_json, superseded_at, created_seq
        FROM prekey WHERE kind = ? AND state = ? ORDER BY created_seq, key_id
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Inserts a generated key, with the transaction's commit as `created_seq`.
private enum PreKeyInsert: StoreStatement {
    /// The insert.
    case insert

    /// Key ID, kind, public key, sealed private key, batch and signed JSON.
    typealias Bindings = Parameters<String, PreKeyKind, [UInt8], SealedBlob, [UInt8], [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO prekey (key_id, kind, public_key, secret, state, batch_id, signed_json, superseded_at, created_seq)
        VALUES (?, ?, ?, ?, 1, ?, ?, NULL, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Moves one batch forward.
private enum BatchTransition: StoreStatement {
    /// Generated to uploading.
    case uploading
    /// Generated or uploading to published; the batch is no longer recorded.
    case published

    /// The batch.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .uploading: "UPDATE prekey SET state = 2 WHERE batch_id = ? AND state = 1"
        case .published: "UPDATE prekey SET state = 3, batch_id = NULL WHERE batch_id = ?"
        }
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Supersedes the published fallback keys when a batch publishes a newer one.
private enum FallbackSupersession: StoreStatement {
    /// The supersession.
    case supersede

    /// The server instant and the publishing batch.
    typealias Bindings = Parameters<Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE prekey SET state = 4, superseded_at = ?1
        WHERE kind = 2 AND state = 3 AND EXISTS (SELECT 1 FROM prekey WHERE batch_id = ?2 AND kind = 2)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes one key.
private enum PreKeyDelete: StoreStatement {
    /// The delete.
    case delete

    /// The key ID text.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM prekey WHERE key_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
