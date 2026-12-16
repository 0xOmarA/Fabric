package import FabricCore
package import FabricStore

/// The users the account stopped ignoring, with the server time before which what they sent was withheld (DC 9.9,
/// `unignored_user`).
///
/// The server leaves an ignored user's messages out of `/sync` and `/messages`; after the unignore they reach the store
/// by many ways: `sync.unignoreRefetch`, a bootstrap snapshot (a `/sync` without `since`, answered with the list as it is
/// then), a page of history, a notification gap fill, a skeleton after a continuity loss, and the live stream itself:
/// the server does not wake a long poll for an event it filters out, so the client's `since` can stay behind the user's
/// messages, and the first incremental sync computed after the unignore carries every one sent since that `since` as
/// news. None of those may present such a message: it was sent before the user could see it. The boundary is the `Date` of the sync response that brought the list without them, the server's
/// own clock, so no local clock is compared with the server's; a response without `Date` takes the newest stored event's
/// `origin_server_ts` instead. `Date` names a whole second (RFC 9110 5.6.7) and the server computed the response at some
/// point inside it, so the boundary is that second's last millisecond: a message sent in the same second as the
/// unignore counts as withheld. Taken at the second's start, a message sent a few hundred milliseconds before the
/// Unblock would count as news, notify, and land after newer messages (`MergeRun.withRepeatedAnchorsAhead`).
///
/// ```swift
/// try UnignoredSenders.record(bob, before: response.serverTime, in: &txn)
/// if try UnignoredSenders.withheld(sender: nid, sentAt: event.originTimestamp, in: txn) { suppress() }
/// ```
package enum UnignoredSenders {
    /// Records that `user` is no longer ignored as of `serverTime` (a response's `Date`, so the last millisecond of that
    /// second is recorded), replacing an earlier record.
    package static func record(_ user: UserNid, before serverTime: Knowledge<ServerInstant>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let before: Int64
        if case .known(let instant) = serverTime {
            before = instant.milliseconds + dateResolutionMilliseconds - 1
        } else {
            before = try txn.query(newestStoredEventQuery, NoBindings()).first ?? 0
        }
        try txn.execute(unignoredUserWrite, Parameters(user, before), effect: .bookkeeping)
    }

    /// The resolution of an HTTP `Date`: one second.
    private static let dateResolutionMilliseconds: Int64 = 1_000

    /// Forgets `user`'s record: they are ignored again.
    static func forget(_ user: UserNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(unignoredUserForget, user, effect: .bookkeeping)
    }

    /// Whether a message `sender` sent at `sentAt` was withheld from the account while it ignored them: the sender is no
    /// longer ignored and the message is no newer than the response that said so.
    package static func withheld(sender: UserNid, sentAt: ServerInstant, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard let before = try txn.query(unignoredBeforeQuery, sender).first else {
            return false
        }
        return sentAt.milliseconds <= before
    }
}

/// Records or replaces one `unignored_user` row.
/// Binds the user and the server time.
private let unignoredUserWrite: some StoreStatement<Parameters<UserNid, Int64>> = SyncModule.statement(
    "INSERT OR REPLACE INTO unignored_user (user_nid, before_ts) VALUES (?1, ?2)"
)

/// Deletes one `unignored_user` row.
/// Binds the user.
private let unignoredUserForget: some StoreStatement<UserNid> = SyncModule.statement("DELETE FROM unignored_user WHERE user_nid = ?1")

/// The server time before which a user's messages were withheld.
/// Once per candidate a page, snapshot or job places.
/// One user's.
/// Binds the user.
/// A primary-key lookup.
private let unignoredBeforeQuery: some HotQuery<UserNid, Int64> = SyncModule.hotQuery("SELECT before_ts FROM unignored_user WHERE user_nid = ?1")

/// The newest `origin_server_ts` the store holds.
/// Its timestamp.
/// Only when a sync response carried no `Date`.
private let newestStoredEventQuery: some StoreQuery<NoBindings, Int64> = SyncModule.query("SELECT coalesce(max(origin_ts), 0) FROM event")
