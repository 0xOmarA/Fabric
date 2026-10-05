internal import FabricCore
internal import FabricCrypto
internal import FabricStore

/// The replay guard (EI 1.5 `megolm_index_use`, 1.20, C41, V5): which event used each (session, index).
///
/// The evidence is the first 8 bytes of SHA-256 over the event ID. The same event decrypted again
/// (re-delivery, `/context`, re-decryption) has the same digest and is not a replay; a different event with the
/// same (session, index) is `duplicateIndex`. An edit has its own index, so it never collides with its original
/// (element-web#12855, matrix-ios-sdk#1408). The table holds no `event_nid`, so it never pins an `event_ref` row
/// (DC 16, attack R2-PERFORMANCE-07); its rows leave with evicted events (`DecryptionService.eventsEvicted`), so
/// replay detection covers retained events only. A digest collision (2^-64 per pair) can only make a replay look
/// like a re-delivery, never the reverse.
///
/// ```swift
/// switch try ReplayGuard.claim(session: nid, index: index, by: eventId, in: &txn) {
/// case .claimed: ...            // first use, or the same event again
/// case .usedByAnotherEvent: ... // duplicateIndex
/// }
/// ```
enum ReplayGuard {
    /// Claims `index` of `session` for `event`.
    static func claim(session: InboundSessionNid, index: MessageIndex, by event: EventId, in txn: inout WriteTransaction)
        throws(StoreFailure) -> IndexClaim
    {
        let digest = Self.digest(of: event)
        let index = Int64(index.value)
        guard let recorded = try txn.query(IndexUseQuery.read, Parameters(session.value, index)).first else {
            try txn.execute(IndexUseInsert.insert, Parameters(session.value, index, digest), effect: .bookkeeping)
            return .claimed
        }
        return recorded == digest ? .claimed : .usedByAnotherEvent
    }

    /// Releases the use of `index` of the session named `session` (an evicted event).
    static func release(session: FabricCore.MegolmSessionId, index: Int64, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(IndexUseDelete.one, Parameters(session.rawValue, index), effect: .bookkeeping)
    }

    /// The first 8 bytes of SHA-256 over the event ID.
    static func digest(of event: EventId) -> [UInt8] {
        Array(SHA256Digest.hash(Array(event.rawValue.utf8)).prefix(8))
    }
}

/// Whether an index use is this event's.
enum IndexClaim: Sendable, Equatable {
    /// The index was unused, or used by this same event.
    case claimed
    /// Another event used the index.
    case usedByAnotherEvent
}

/// Reads one index use.
private enum IndexUseQuery: StoreQuery {
    /// The read.
    case read

    /// Session integer and index.
    typealias Bindings = Parameters<Int64, Int64>
    /// The digest.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT event_digest FROM megolm_index_use WHERE session_nid = ? AND message_index = ?" }

    /// Runs per decrypted event.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Records one index use.
private enum IndexUseInsert: StoreStatement {
    /// The insert.
    case insert

    /// Session integer, index and digest.
    typealias Bindings = Parameters<Int64, Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO megolm_index_use (session_nid, message_index, event_digest) VALUES (?, ?, ?)"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Deletes one index use, found through the session's ID.
private enum IndexUseDelete: StoreStatement {
    /// The deletion.
    case one

    /// Session ID and index.
    typealias Bindings = Parameters<String, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        DELETE FROM megolm_index_use
        WHERE session_nid = (SELECT session_nid FROM inbound_megolm WHERE session_id = ?1) AND message_index = ?2
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
