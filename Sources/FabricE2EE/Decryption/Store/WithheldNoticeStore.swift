internal import FabricCore
internal import FabricCrypto
package import FabricProtocol
internal import FabricStore

/// The repository of `withheld_notice` (EI 1.5, 1.16, 1.20): the `m.room_key.withheld` notices received, one per
/// session, to-device sender and channel, a keyed upsert so a re-delivered notice changes nothing.
///
/// A notice is read only for the events of the user who sent it (the to-device `sender`, which the server attaches), so
/// nobody labels another person's messages. Of that user's notices, the one over the Olm channel of the device that
/// created the session wins over one in clear; within a channel the newest wins. A notice only names why a message
/// cannot be read: it never stops the key request to this account's other devices or the backup lookup.
///
/// ```swift
/// try WithheldNoticeStore.record(.unverified, session: id, sender: bobNid, via: .clear, in: &txn)
/// switch try WithheldNoticeStore.notice(for: id, sentBy: bobNid, in: txn) { case .found(let code): ... }
/// ```
package enum WithheldNoticeStore {
    /// Records the notice `user` sent over `via` for `session` at this commit, replacing an earlier code of that user and
    /// channel; the write marks `effect`.
    static func record(
        _ code: WithheldCode, session: FabricCore.MegolmSessionId, sender user: UserNid, via: WithheldVia, effect: StatementEffect,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(NoticeUpsert.upsert, Parameters(session.rawValue, user, via, code.wireValue), effect: effect)
    }

    /// The code of `user`'s notice about `session`: the one over the creating device's Olm channel when there is one,
    /// else the newest in clear.
    static func notice<Source: CryptoStateSource & ~Copyable>(
        for session: FabricCore.MegolmSessionId, sentBy user: UserNid, in source: borrowing Source
    ) throws(StoreFailure) -> WithheldLookup {
        guard let code = try source.query(NoticeQuery.bySession, Parameters(session.rawValue, user)).first else {
            return .confirmedAbsent
        }
        return .found(WithheldCode(wireValue: code))
    }
}

/// What a transaction knows about withheld notices for one session.
package enum WithheldLookup: Sendable, Equatable {
    /// A notice with this code.
    case found(WithheldCode)
    /// No notice.
    case confirmedAbsent
}

/// How a withheld notice reached this device (`withheld_notice.via`), in rising order of weight.
enum WithheldVia: Int64, PersistedCode, CaseIterable, Sendable, Hashable {
    /// In clear, or inside an Olm message from a device other than the one whose key the notice names.
    case clear = 1
    /// Inside an Olm message from the device whose key the notice names (`sender_key`), the session's creator.
    case creatorChannel = 2
}

/// Records one notice.
private enum NoticeUpsert: StoreStatement {
    /// The upsert at this commit.
    case upsert

    /// Session, sender, channel and code.
    typealias Bindings = Parameters<String, UserNid, WithheldVia, String>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO withheld_notice (session_id, sender_nid, via, code, received_seq)
        VALUES (?1, ?2, ?3, ?4, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (session_id, sender_nid, via) DO UPDATE SET code = excluded.code, received_seq = excluded.received_seq
        WHERE code IS NOT excluded.code
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The weightiest notice of one session from one user.
private enum NoticeQuery: StoreQuery {
    /// By session and user.
    case bySession

    /// The session and the user.
    typealias Bindings = Parameters<String, UserNid>
    /// The code.
    typealias Row = String

    /// The SQL: the creating device's notice first (`via` 2); the primary key leaves one row per channel, so nothing else
    /// orders.
    var sql: StaticString {
        "SELECT code FROM withheld_notice WHERE session_id = ?1 AND sender_nid = ?2 ORDER BY via DESC LIMIT 1"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
