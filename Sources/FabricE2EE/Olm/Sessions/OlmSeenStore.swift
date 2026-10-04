package import FabricCore
package import FabricCrypto
package import FabricStore

/// The repository of `olm_seen` (EI 1.5, 1.15, 1.16): the digest of every Olm message this device tried to
/// decrypt, so a re-delivered to-device message is skipped before decryption.
///
/// vodozemac refuses to decrypt an Olm message twice (V3); without this table a duplicate delivery after a
/// crash would look like a wedged session and trigger channel repair. The digest is recorded whether or not
/// the message decrypted, in the same transaction as the session's successor (C40).
///
/// ```swift
/// let digest = OlmMessageDigest(sender: senderKey, message: ciphertext)
/// guard case .new = try OlmSeenStore.lookup(digest, in: txn) else { return .duplicate }
/// try OlmSeenStore.record(digest, in: &txn)
/// ```
package enum OlmSeenStore {
    /// Commits after which a digest may be pruned (EI 1.34 `e2ee.prune`).
    package static let retentionCommits: Int64 = 100_000

    /// Whether `digest` was seen.
    package static func lookup<Source: CryptoStateSource & ~Copyable>(
        _ digest: OlmMessageDigest, in source: borrowing Source
    ) throws(StoreFailure) -> SeenLookup {
        try source.query(SeenQuery.read, digest.bytes).isEmpty ? .new : .seen
    }

    /// Records `digest` at this commit; recording a known digest changes nothing.
    package static func record(_ digest: OlmMessageDigest, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(SeenInsert.insert, digest.bytes, effect: .bookkeeping)
    }

    /// Removes digests recorded more than `retentionCommits` commits before `now`.
    package static func prune(before now: CommitSeq, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(SeenPrune.prune, now.value - retentionCommits, effect: .bookkeeping)
    }
}

/// The digest of one Olm message: SHA-256 over the sender's identity key, the message type and the message
/// bytes (EI 1.5 `olm_seen.digest`).
package struct OlmMessageDigest: Sendable, Hashable {
    /// The 32 digest bytes.
    package let bytes: [UInt8]

    /// The digest of `message` from the device whose identity key is `sender`.
    package init(sender: Curve25519PublicKey, message: FabricCrypto.OlmCiphertext) {
        let type: UInt8 =
            switch message.type {
            case .preKey: 0
            case .normal: 1
            }
        bytes = SHA256Digest.hash(sender.bytes + [type] + message.bytes)
    }
}

/// Whether a message was seen.
package enum SeenLookup: Sendable, Equatable {
    /// First delivery.
    case new
    /// Re-delivered: skip it.
    case seen
}

/// Reads one digest.
private enum SeenQuery: StoreQuery {
    /// The read.
    case read

    /// The digest.
    typealias Bindings = [UInt8]
    /// The commit that recorded it.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT seen_seq FROM olm_seen WHERE digest = ?" }

    /// Runs per to-device message.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Records one digest.
private enum SeenInsert: StoreStatement {
    /// The insert, at this commit.
    case insert

    /// The digest.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO olm_seen (digest, seen_seq) VALUES (?, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)) ON CONFLICT DO NOTHING"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes old digests.
private enum SeenPrune: StoreStatement {
    /// The prune.
    case prune

    /// The oldest commit kept.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "DELETE FROM olm_seen WHERE seen_seq < ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
