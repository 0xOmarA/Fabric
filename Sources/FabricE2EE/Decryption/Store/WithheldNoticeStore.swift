package import FabricCore
internal import FabricCrypto
package import FabricProtocol
package import FabricStore

/// The repository of `withheld_notice` (EI 1.5, 1.16, 1.20): the `m.room_key.withheld` notices received per
/// session and sending device, a keyed upsert so a re-delivered notice changes nothing.
///
/// ```swift
/// try WithheldNoticeStore.record(.unverified, session: id, sender: curve, in: &txn)
/// switch try WithheldNoticeStore.notice(for: id, in: txn) { case .found(let code): ...; case .confirmedAbsent: ... }
/// ```
package enum WithheldNoticeStore {
    /// Records the notice of `sender` for `session` at this commit, replacing an earlier code of that sender.
    static func record(
        _ code: WithheldCode, session: FabricCore.MegolmSessionId, sender: Curve25519PublicKey, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(
            NoticeUpsert.upsert, Parameters(session.rawValue, sender.bytes, code.wireValue), effect: .bookkeeping)
    }

    /// The code of the newest notice about `session`.
    package static func notice<Source: CryptoStateSource & ~Copyable>(for session: FabricCore.MegolmSessionId, in source: borrowing Source)
        throws(StoreFailure) -> WithheldLookup
    {
        guard let code = try source.query(NoticeQuery.bySession, session.rawValue).first else {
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

    /// Session, sender key and code.
    typealias Bindings = Parameters<String, [UInt8], String>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO withheld_notice (session_id, sender_curve, code, received_seq)
        VALUES (?1, ?2, ?3, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (session_id, sender_curve) DO UPDATE SET code = excluded.code, received_seq = excluded.received_seq
        WHERE code IS NOT excluded.code
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The newest notice of one session.
private enum NoticeQuery: StoreQuery {
    /// By session.
    case bySession

    /// The session.
    typealias Bindings = String
    /// The code.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT code FROM withheld_notice WHERE session_id = ? ORDER BY received_seq DESC, sender_curve LIMIT 1"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
