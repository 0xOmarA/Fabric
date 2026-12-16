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
private enum OneTimeKeyPrune {
    /// Binds the limit.
    /// The newest keys by commit, then by ID, are kept.
    static let prune: some StoreStatement<Int64> = E2EEModule.statement(
        """
        DELETE FROM prekey WHERE kind = 1 AND state = 3 AND key_id IN (
          SELECT key_id FROM prekey WHERE kind = 1 AND state = 3 ORDER BY created_seq DESC, key_id DESC LIMIT -1 OFFSET ?)
        """
    )
}

/// Removes superseded fallback keys.
private enum FallbackRemoval {
    /// Every superseded fallback key.
    static let allSuperseded: some StoreStatement<NoBindings> = E2EEModule.statement("DELETE FROM prekey WHERE kind = 2 AND state = 4")
}

/// Removes superseded fallback keys superseded at or before an instant.
private enum FallbackExpiry {
    /// The expiry.
    /// Binds the cutoff in homeserver milliseconds.
    static let expire: some StoreStatement<Int64> = E2EEModule.statement(
        "DELETE FROM prekey WHERE kind = 2 AND state = 4 AND superseded_at <= ?"
    )
}

/// Publishes one batch without touching other keys.
private enum BatchPublication {
    /// The publication.
    /// Binds the batch.
    static let publish: some StoreStatement<[UInt8]> = E2EEModule.statement(
        "UPDATE prekey SET state = 3, batch_id = NULL WHERE batch_id = ?"
    )
}
