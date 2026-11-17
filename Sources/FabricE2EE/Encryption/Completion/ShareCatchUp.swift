internal import FabricCore
package import FabricStore
package import FabricWork
internal import os
internal import Synchronization

/// Catching a refused device up (EI 1.18): a device whose share of a session was withheld with `m.unverified` (its owner
/// had not cross-signed it, or the account's choice left it out) and that qualifies later, because the account widened its
/// choice or the device's owner verified it, gets that session from the first message index it was refused (while the
/// session is at most a week old, `ShareContext.reach`; never a message older than that), for every
/// session this Mac still holds that refused it: the room's active session and the replaced ones `retired_outbound` keeps
/// for it (seven days at most). The messages already sent become readable there without being sent again.
///
/// What can change a verdict marks the user (`share_catch_up`): a device query answered for them (a device cross-signed,
/// `DeferredShareWake`), a pin of theirs verified (`IdentityPins`), a choice changed (`SharingPolicyStore`). Once per sync
/// batch (`CryptoIngest.applyKeyMetadata`), `pass` queues one share completion (`e2ee.completeShares`, the late-share step
/// a send and a repaired channel use) for at most `sessionsPerPass` sessions of the oldest marks; the completion plans as
/// the room's next send does, so a device that left the room, or still does not qualify, gets nothing. A session is
/// queued once per mark and process, so a device that never qualifies is not asked about again in a loop; a mark goes once
/// every session of its user was queued, and a new mark (a list answered, a choice changed, a key replaced while it
/// refused the user's devices, `OutboundLifecycle`) looks again. A device's catch-up is done only once every session
/// still held that refused it was shared to it or owes it nothing: a key marked for replacement, whose late share finds
/// nothing to do, is caught up once the next send replaced it and it is a kept replaced session.
///
/// ```swift
/// try ShareCatchUp.mark([bob], in: &txn)                 // bob's devices may qualify now
/// _ = try catchUp.pass(creator: creator, in: &txn)       // once per sync batch
/// ```
package final class ShareCatchUp: Sendable {
    /// The sessions one pass queues at most: twenty completions per sync batch, each a to-device request per device at most.
    package static let sessionsPerPass = 20
    /// The marks one pass looks at.
    static let marksPerPass: Int64 = 50

    /// The (user, mark, session) triples this process queued already.
    private let queued = Mutex<Set<String>>([])

    /// A catch-up with nothing queued yet.
    package init() {}

    /// Marks `users` whose refused devices may qualify now; a user with no withheld share is not marked.
    package static func mark(_ users: [UserNid], in txn: inout WriteTransaction) throws(StoreFailure) {
        for user in users {
            try txn.execute(CatchUpUserMark.insert, user, effect: .bookkeeping)
        }
    }

    /// Marks every user with a withheld share of a session of `room` (a room's choice changed), or of any room (the
    /// account's choice changed).
    package static func markRefused(in room: RoomNid?, in txn: inout WriteTransaction) throws(StoreFailure) {
        switch room {
        case .some(let room): try txn.execute(CatchUpRoomMark.insert, room, effect: .bookkeeping)
        case .none: try txn.execute(CatchUpEveryoneMark.insert, NoBindings(), effect: .bookkeeping)
        }
    }

    /// Queues the share completions of the oldest marks' sessions, at most `sessionsPerPass`; returns how many it queued.
    @discardableResult
    package func pass(creator: IntentCreator, in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        let marks = try txn.query(CatchUpMarks.oldest, Self.marksPerPass)
        guard !marks.isEmpty, creator.registers(CompleteSharesKind.self) else {
            return 0
        }
        var budget = Self.sessionsPerPass
        for mark in marks {
            let candidates = try txn.query(CatchUpSessions.ofUser, mark.user)
            let fresh = queued.withLock { queued in candidates.filter { !queued.contains(Self.pair(mark, $0.session)) } }
            for candidate in fresh.prefix(budget) {
                guard let session = try? MegolmSessionId(candidate.session), let room = try? RoomId(candidate.room) else {
                    continue
                }
                _ = try creator.insert(
                    NewIntent<CompleteSharesKind>(
                        id: IntentID.random(), payload: CompleteSharesPayload(room: room, session: session, purpose: .roomEvent),
                        key: IdempotencyKey(kind: CompleteSharesKind.id, naturalText: "catchup|\(mark.user.value)|\(mark.seq)|" + candidate.session),
                        source: .internalWork, dependencies: [], trace: TraceID.random()),
                    in: &txn)
                queued.withLock { _ = $0.insert(Self.pair(mark, candidate.session)) }
            }
            let taken = min(fresh.count, budget)
            budget -= taken
            if taken == fresh.count {
                try txn.execute(CatchUpDone.delete, mark.user, effect: .bookkeeping)
            }
            if budget == 0 {
                break
            }
        }
        let sent = Self.sessionsPerPass - budget
        if sent > 0 {
            Log.crypto.info("refused devices caught up: \(sent, privacy: .public) sessions queued for their late shares")
        }
        return sent
    }

    /// The memory key of one mark's session.
    private static func pair(_ mark: CatchUpMarkRow, _ session: String) -> String {
        "\(mark.user.value)|\(mark.seq)|\(session)"
    }
}

/// One mark.
private struct CatchUpMarkRow: SQLRowDecodable, Sendable {
    /// The user.
    let user: UserNid
    /// The commit that marked it.
    let seq: Int64

    /// Decodes `user_nid, marked_seq`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        user = try row.userNid(0)
        seq = try row.int64(1)
    }
}

/// One session a user's device was refused, with its room.
private struct CatchUpSessionRow: SQLRowDecodable, Sendable {
    /// `session_id`.
    let session: String
    /// The room's ID.
    let room: String

    /// Decodes `session_id, room_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        session = try row.text(0)
        room = try row.text(1)
    }
}

/// The oldest marks.
private enum CatchUpMarks: StoreQuery {
    /// Oldest first.
    case oldest

    /// The limit.
    typealias Bindings = Int64
    /// One mark.
    typealias Row = CatchUpMarkRow

    /// The SQL.
    var sql: StaticString { "SELECT user_nid, marked_seq FROM share_catch_up ORDER BY marked_seq, user_nid LIMIT ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The sessions this Mac still holds whose share to one of the user's devices is withheld as unverified.
private enum CatchUpSessions: StoreQuery {
    /// By user.
    case ofUser

    /// The user.
    typealias Bindings = UserNid
    /// One session and its room.
    typealias Row = CatchUpSessionRow

    /// The SQL: the user's withheld shares through `key_share_by_user`, of sessions still held, active or retired.
    var sql: StaticString {
        """
        SELECT DISTINCT k.session_id, r.room_id FROM key_share AS k
        JOIN (SELECT session_id, room_nid FROM outbound_megolm UNION ALL SELECT session_id, room_nid FROM retired_outbound) AS s
          ON s.session_id = k.session_id
        JOIN room_ref AS r ON r.room_nid = s.room_nid
        WHERE k.user_nid = ?1 AND k.state = 4 AND k.withheld_code = 'm.unverified'
        ORDER BY k.session_id
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Marks one user, when a withheld share of theirs exists; a mark keeps the commit that first made it.
private enum CatchUpUserMark: StoreStatement {
    /// The insert.
    case insert

    /// The user.
    typealias Bindings = UserNid

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO share_catch_up (user_nid, marked_seq)
        SELECT ?1, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
        WHERE EXISTS (SELECT 1 FROM key_share WHERE user_nid = ?1 AND state = 4 AND withheld_code = 'm.unverified')
        ON CONFLICT (user_nid) DO NOTHING
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Marks every user with a withheld share of a session of one room.
private enum CatchUpRoomMark: StoreStatement {
    /// The insert.
    case insert

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO share_catch_up (user_nid, marked_seq)
        SELECT DISTINCT k.user_nid, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1) FROM key_share AS k
        JOIN (SELECT session_id, room_nid FROM outbound_megolm UNION ALL SELECT session_id, room_nid FROM retired_outbound) AS s
          ON s.session_id = k.session_id
        WHERE s.room_nid = ?1 AND k.state = 4 AND k.withheld_code = 'm.unverified'
        ON CONFLICT (user_nid) DO NOTHING
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Marks every user with a withheld share.
private enum CatchUpEveryoneMark: StoreStatement {
    /// The insert.
    case insert

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO share_catch_up (user_nid, marked_seq)
        SELECT DISTINCT user_nid, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1) FROM key_share
        WHERE state = 4 AND withheld_code = 'm.unverified'
        ON CONFLICT (user_nid) DO NOTHING
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes a user's mark once every session of theirs was queued.
private enum CatchUpDone: StoreStatement {
    /// The delete.
    case delete

    /// The user.
    typealias Bindings = UserNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM share_catch_up WHERE user_nid = ?1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
