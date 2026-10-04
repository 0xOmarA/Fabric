package import FabricCore
package import FabricStore

/// The retention rules of one-time and fallback private keys (EI 1.13), as statements over `prekey`.
///
/// A one-time key's private half is kept until the pre-key message that uses it creates a session (V9), up to
/// the newest 1,000 published keys (servers may hold many; tuwunel holds 256, T2). At most two fallback private
/// keys exist: the superseded one is removed when a newer one is superseded, or once the homeserver's clock has
/// passed its supersession by an hour and a later sync batch carried fewer than 100 to-device events, so the
/// backlog that might still hold pre-key messages for it is drained.
///
/// ```swift
/// try PreKeyRetention.removeSupersededFallbacks(in: &txn)            // before a newer fallback is superseded
/// try PreKeyRetention.expireFallbacks(now: serverNow, in: &txn)       // after a drained batch
/// ```
package enum PreKeyRetention {
    /// Published one-time keys kept at most.
    package static let publishedOneTimeKeyLimit: Int64 = 1_000
    /// How long a superseded fallback key is kept after its supersession, in homeserver time.
    package static let fallbackGrace = Duration.seconds(3_600)

    /// Removes the oldest published one-time keys beyond the newest 1,000.
    package static func pruneOneTimeKeys(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(OneTimeKeyPrune.prune, publishedOneTimeKeyLimit, effect: .bookkeeping)
    }

    /// Removes every superseded fallback key; runs just before a newer fallback supersedes the current one.
    package static func removeSupersededFallbacks(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(FallbackRemoval.allSuperseded, NoBindings(), effect: .bookkeeping)
    }

    /// Removes the superseded fallback keys whose grace has passed at `now` (homeserver time).
    package static func expireFallbacks(now: ServerInstant, in txn: inout WriteTransaction) throws(StoreFailure) {
        let cutoff = now.advanced(by: .zero - fallbackGrace)
        try txn.execute(FallbackExpiry.expire, cutoff.milliseconds, effect: .bookkeeping)
    }

    /// Marks the keys of `batch` published without superseding older fallback keys: used when the upload's
    /// response carried no homeserver time to stamp the supersession with, so the older key stays usable until
    /// a later publication supersedes both.
    package static func publishWithoutSupersession(batch: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(BatchPublication.publish, batch.bytes, effect: .bookkeeping)
    }
}

/// Removes one-time keys beyond the newest `limit` published ones.
private enum OneTimeKeyPrune: StoreStatement {
    /// The prune.
    case prune

    /// The limit.
    typealias Bindings = Int64

    /// The SQL; the newest keys by commit, then by ID, are kept.
    var sql: StaticString {
        """
        DELETE FROM prekey WHERE kind = 1 AND state = 3 AND key_id IN (
          SELECT key_id FROM prekey WHERE kind = 1 AND state = 3 ORDER BY created_seq DESC, key_id DESC LIMIT -1 OFFSET ?)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes superseded fallback keys.
private enum FallbackRemoval: StoreStatement {
    /// Every superseded fallback key.
    case allSuperseded

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM prekey WHERE kind = 2 AND state = 4" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes superseded fallback keys superseded at or before an instant.
private enum FallbackExpiry: StoreStatement {
    /// The expiry.
    case expire

    /// The cutoff in homeserver milliseconds.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "DELETE FROM prekey WHERE kind = 2 AND state = 4 AND superseded_at <= ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Publishes one batch without touching other keys.
private enum BatchPublication: StoreStatement {
    /// The publication.
    case publish

    /// The batch.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "UPDATE prekey SET state = 3, batch_id = NULL WHERE batch_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
