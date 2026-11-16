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
            before = try txn.query(NewestStoredEventQuery.timestamp, NoBindings()).first ?? 0
        }
        try txn.execute(UnignoredUserWrite.record, Parameters(user, before), effect: .bookkeeping)
    }

    /// The resolution of an HTTP `Date`: one second.
    private static let dateResolutionMilliseconds: Int64 = 1_000

    /// Forgets `user`'s record: they are ignored again.
    static func forget(_ user: UserNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(UnignoredUserForget.row, user, effect: .bookkeeping)
    }

    /// Whether a message `sender` sent at `sentAt` was withheld from the account while it ignored them: the sender is no
    /// longer ignored and the message is no newer than the response that said so.
    package static func withheld(sender: UserNid, sentAt: ServerInstant, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard let before = try txn.query(UnignoredBeforeQuery.ofUser, sender).first else {
            return false
        }
        return sentAt.milliseconds <= before
    }
}

/// Records or replaces one `unignored_user` row.
private enum UnignoredUserWrite: StoreStatement {
    /// The row.
    case record

    /// The user and the server time.
    typealias Bindings = Parameters<UserNid, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO unignored_user (user_nid, before_ts) VALUES (?1, ?2)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes one `unignored_user` row.
private enum UnignoredUserForget: StoreStatement {
    /// The row.
    case row

    /// The user.
    typealias Bindings = UserNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM unignored_user WHERE user_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The server time before which a user's messages were withheld.
private enum UnignoredBeforeQuery: StoreQuery {
    /// One user's.
    case ofUser

    /// The user.
    typealias Bindings = UserNid
    /// Milliseconds.
    typealias Row = Int64

    /// The SQL; a primary-key lookup.
    var sql: StaticString { "SELECT before_ts FROM unignored_user WHERE user_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Once per candidate a page, snapshot or job places.
    var heat: StatementHeat { .hot }
}

/// The newest `origin_server_ts` the store holds.
private enum NewestStoredEventQuery: StoreQuery {
    /// Its timestamp.
    case timestamp

    /// No parameters.
    typealias Bindings = NoBindings
    /// Milliseconds.
    typealias Row = Int64

    /// The SQL; only when a sync response carried no `Date`.
    var sql: StaticString { "SELECT coalesce(max(origin_ts), 0) FROM event" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
