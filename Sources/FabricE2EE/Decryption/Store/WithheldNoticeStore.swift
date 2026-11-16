internal import FabricCore
internal import FabricCrypto
package import FabricProtocol
internal import FabricStore

/// The repository of `withheld_notice` (EI 1.5, 1.16, 1.20): the `m.room_key.withheld` notices that arrived over an
/// Olm channel from the device that created the session, per session and device, a keyed upsert so a re-delivered
/// notice changes nothing. A notice counts only for the events of the user its channel authenticated, and only when the
/// event does not name another sending device.
///
/// ```swift
/// try WithheldNoticeStore.record(.unverified, session: id, sender: curve, user: bobNid, in: &txn)
/// switch try WithheldNoticeStore.notice(for: id, sentBy: bobNid, device: curve, in: txn) { case .found(let code): ... }
/// ```
package enum WithheldNoticeStore {
    /// Records the notice that `user`'s device `sender` sent over its Olm channel for `session` at this commit, replacing
    /// an earlier code of that device.
    static func record(
        _ code: WithheldCode, session: FabricCore.MegolmSessionId, sender: Curve25519PublicKey, user: UserNid,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(
            NoticeUpsert.upsert, Parameters(session.rawValue, sender.bytes, user, code.wireValue), effect: .bookkeeping)
    }

    /// The code of the newest notice about `session` from a device of `user`, the event's sender; when the event names
    /// its sending device's key (`device`, the deprecated `sender_key`), from that device only.
    static func notice<Source: CryptoStateSource & ~Copyable>(
        for session: FabricCore.MegolmSessionId, sentBy user: UserNid, device: Curve25519PublicKey?, in source: borrowing Source
    ) throws(StoreFailure) -> WithheldLookup {
        guard let code = try source.query(NoticeQuery.bySession, Parameters(session.rawValue, user, device?.bytes)).first else {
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

/// Records one notice.
private enum NoticeUpsert: StoreStatement {
    /// The upsert at this commit.
    case upsert

    /// Session, sender key, sender user and code.
    typealias Bindings = Parameters<String, [UInt8], UserNid, String>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO withheld_notice (session_id, sender_curve, sender_nid, code, received_seq)
        VALUES (?1, ?2, ?3, ?4, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (session_id, sender_curve) DO UPDATE SET sender_nid = excluded.sender_nid, code = excluded.code,
          received_seq = excluded.received_seq
        WHERE code IS NOT excluded.code OR sender_nid IS NOT excluded.sender_nid
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The newest notice of one session from one user, from one of their devices when the key is given.
private enum NoticeQuery: StoreQuery {
    /// By session, user and optional device key.
    case bySession

    /// The session, the user and the device key or `NULL`.
    typealias Bindings = Parameters<String, UserNid, [UInt8]?>
    /// The code.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT code FROM withheld_notice WHERE session_id = ?1 AND sender_nid = ?2 AND (?3 IS NULL OR sender_curve = ?3)
        ORDER BY received_seq DESC, sender_curve LIMIT 1
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
