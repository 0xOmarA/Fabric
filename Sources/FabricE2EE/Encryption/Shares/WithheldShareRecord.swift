package import FabricCore
package import FabricCrypto
package import FabricProtocol
package import FabricStore

/// The repository of `withheld_share` (module versions 7 and 8): every device an outbound session's key was withheld
/// from, from which message index it was entitled to it, and why it did not get it, kept after the session's
/// `key_share` and `deferred_recipient` rows go at rotation (EI 1.19), so a message the account sent can still say which
/// people's devices cannot read it and why (DESIGN 3.12, the message menu's last section).
///
/// Written in the transaction that writes the share it follows, with the reason read in that transaction
/// (`KeyRefusalReason.of`):
/// - `KeyShareStore`: a share that becomes `withheld` or `withheldRetrying` records its device, and a share that later
///   becomes `encrypted` (a late share: the key is encrypted to that device in a to-device request, which goes out by the
///   outbox's own retries) removes it when the share starts at or before the index the record names, since that device
///   can read every message it was owed after all; a share that starts later keeps the row and marks `readable_from`, so the earlier messages still name
///   it (the upgrades audit's U-A-3); a device refused as unverified that qualifies later starts at the index it was
///   refused (EI 1.18's catch-up), so its row goes. `pending` leaves the record as
///   it is: the device cannot read anything yet, and every share starts there, so it costs no statement. (`sent` is
///   written in bulk by the outbox, from `encrypted`.)
/// - `DeferredRecipientStore`: a user whose device list had not arrived when the send stopped waiting records one row
///   for all their devices (`device_id` ''), the server not answering or the list still on its way; the row goes when
///   the list arrives and the user's devices get shares of their own.
///
/// Rotation leaves the rows: they describe messages already sent.
///
/// ```swift
/// let refused = try WithheldShareRecord.devices(of: session, in: snapshot)
/// ```
package enum WithheldShareRecord {
    /// Every device `session`'s key was withheld from and that has not received it since, in user and device order.
    package static func devices<Source: CryptoStateSource & ~Copyable>(
        of session: FabricCore.MegolmSessionId, in source: borrowing Source
    ) throws(StoreFailure) -> [WithheldShare] {
        try source.query(WithheldShareQuery.ofSession, session.rawValue)
    }

    /// Follows one share's new progress: a withheld share is recorded with its code and reason, an encrypted one removes
    /// the record. The record is read only when a message's menu opens, so it marks no input (the share's own write marks
    /// `outgoing`).
    static func follow(
        _ row: KeyShareRow, session: FabricCore.MegolmSessionId, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        switch row.progress {
        case .withheld(let code, _):
            let reason = try KeyRefusalReason.of(code, user: row.user, device: row.device, in: txn)
            try record(session: session, user: row.user, target: row.device.rawValue, code: code, fromIndex: row.fromIndex, reason: reason, in: &txn)
        case .withheldRetrying:
            try record(session: session, user: row.user, target: row.device.rawValue, code: .noOlm, fromIndex: row.fromIndex, reason: .noChannelYet, in: &txn)
        case .encrypted, .sent:
            // The device gets the key from `row.fromIndex`: the record goes only if that covers every message it was owed;
            // otherwise it keeps naming the device for the messages before. A refused device
            // that qualifies later starts at the index it was refused (EI 1.18's catch-up), which covers them all.
            let index = Int64(row.fromIndex)
            try txn.execute(WithheldShareDeleteCovered.covered, Parameters(session.rawValue, row.user, row.device.rawValue, index), effect: .bookkeeping)
            try txn.execute(WithheldShareReadable.from, Parameters(session.rawValue, row.user, row.device.rawValue, index), effect: .bookkeeping)
        case .pending:
            break
        }
    }

    /// Records a user whose device list had not arrived when a send of `session` stopped waiting: the server not
    /// answering (the user's list is `failing`) or the list still on its way.
    static func deferred(_ recipient: DeferredRecipient, session: FabricCore.MegolmSessionId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let reason: KeyRefusalReason =
            switch try TrackedUserStore.user(recipient.user, in: txn) {
            case .found(let tracked) where tracked.listState.isFailing: .serverUnreachable
            case .found, .confirmedAbsent: .deviceListPending
            }
        try record(session: session, user: recipient.user, target: "", code: .noOlm, fromIndex: recipient.fromIndex, reason: reason, in: &txn)
    }

    /// Removes the row of a deferred user of `session`, whose devices now have shares of their own.
    static func deferredResolved(user: UserNid, session: FabricCore.MegolmSessionId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(WithheldShareDelete.one, Parameters(session.rawValue, user, ""), effect: .bookkeeping)
    }

    /// Records the devices of `users` whose keys don't check out (listed wrongly, or keys changed while listed, C64) as not
    /// getting `session`'s key, from `fromIndex`, the
    /// message the send uses; a device already recorded keeps the first message it missed. No notice goes out: the device
    /// is none Fabric knows.
    static func listedWrongly(_ users: [UserNid], session: FabricCore.MegolmSessionId, fromIndex: UInt32, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        for user in users {
            for refused in try WrongListingStore.refusedDevices(of: user, in: txn) {
                try txn.execute(
                    WithheldShareFirst.insert,
                    Parameters(session.rawValue, user, refused, WithheldCode.blacklisted.wireValue, Int64(fromIndex), KeyRefusalReason.listedWrongly),
                    effect: .bookkeeping)
            }
        }
    }

    /// Writes one row.
    private static func record(
        session: FabricCore.MegolmSessionId, user: UserNid, target: String, code: WithheldCode, fromIndex: UInt32, reason: KeyRefusalReason,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(
            WithheldShareWrite.upsert, Parameters(session.rawValue, user, target, code.wireValue, Int64(fromIndex), reason),
            effect: .bookkeeping)
    }
}

/// Why a device did not get a sent message's key (`withheld_share.reason`, module version 8). Fabric withholds only with
/// `m.unverified` (the sharing policy) and `m.no_olm` (no encrypted channel); the stored code of each case never changes.
package enum KeyRefusalReason: Int64, PersistedCode, CaseIterable, Sendable {
    /// Written at version 7, before reasons were kept: read from the code and today's trust.
    case recordedBeforeReasons = 0
    /// Its owner publishes a cross-signing identity and has not signed this device with it (`m.unverified`).
    case deviceNotVerified = 1
    /// Its owner publishes no cross-signing identity, and the sharing setting gives keys only to signed devices
    /// (`m.unverified`).
    case ownerHasNoIdentity = 2
    /// Its owner signed it, but the sharing setting gives keys only to people this account verified, and this account has
    /// not verified the owner (`m.unverified`, `verifiedUsersOnly`).
    case ownerNotVerified = 3
    /// No encrypted channel to the device could be set up within the send's wait (`m.no_olm`: it offered no one-time
    /// key, or the claim did not answer); the key follows once one can.
    case noChannelYet = 4
    /// The user's device list had not arrived when the send stopped waiting; the key follows when it arrives.
    case deviceListPending = 5
    /// The user's server did not answer the device query (the list is `failing`); the key follows when it answers.
    case serverUnreachable = 6
    /// The user's server listed it wrongly (`WrongListingStore`): it is no device Fabric stores, so no sharing choice gives
    /// it the key, and no notice goes to it (module version 14).
    case listedWrongly = 7

    /// Whether the device was refused as unverified (`m.unverified`): a choice of every device (`SharingPolicy.allDevices`)
    /// lets it in, and the catch-up gives it the key (EI 1.18).
    package var isUnverified: Bool {
        switch self {
        case .recordedBeforeReasons, .deviceNotVerified, .ownerHasNoIdentity, .ownerNotVerified: true
        case .noChannelYet, .deviceListPending, .serverUnreachable, .listedWrongly: false
        }
    }

    /// The reason a share withheld from `device` of `user` with `code` records: an `m.unverified` is told apart by the
    /// owner's identity and the device's signature as this transaction reads them.
    static func of(_ code: WithheldCode, user: UserNid, device: DeviceId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> KeyRefusalReason {
        switch code {
        case .unverified:
            guard case .publishes = try IdentityStandings.identity(of: user, in: txn) else {
                return .ownerHasNoIdentity
            }
            guard case .interned(let owner) = try txn.identifier(of: user),
                let stored = try DeviceStore.devices(of: user, in: txn).first(where: { $0.id == device }),
                case .crossSigned = try IdentityStandings.signing(of: stored, owner: owner, in: txn)
            else {
                return .deviceNotVerified
            }
            return .ownerNotVerified
        case .noOlm, .blacklisted, .unauthorised, .unavailable, .historyNotShared, .unknown:
            return .noChannelYet
        }
    }
}

/// One row of the record: a device, or every device of a user whose list had not arrived, that a session's key was
/// withheld from, with the code its notice carried, the first message index it was entitled to, and why.
package struct WithheldShare: Sendable, Equatable, SQLRowDecodable {
    /// The owner.
    package let user: UserNid
    /// The device, or all of the user's devices.
    package let target: DeviceTarget
    /// The code of the notice.
    package let code: WithheldCode
    /// The first message index the device was entitled to: messages before it were never meant for it.
    package let fromIndex: UInt32
    /// Why it did not get the key.
    package let reason: KeyRefusalReason
    /// The index from which the device got the key later, nil while it has none.
    package let readableFrom: UInt32?

    /// A record from its parts.
    package init(user: UserNid, target: DeviceTarget, code: WithheldCode, fromIndex: UInt32, reason: KeyRefusalReason, readableFrom: UInt32? = nil) {
        self.user = user
        self.target = target
        self.code = code
        self.fromIndex = fromIndex
        self.reason = reason
        self.readableFrom = readableFrom
    }

    /// Whether this row counts against the message at `index` of its session: from the index the device was entitled to
    /// the key from (a device added later never had the earlier messages to miss), and below the index it got the key
    /// from later, if it did.
    package func counts(against index: MessageIndex) -> Bool {
        fromIndex <= index.value && readableFrom.map { index.value < $0 } ?? true
    }

    /// Decodes `user_nid, device_id, withheld_code, from_index, reason`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        user = try row.userNid(0)
        let device = try row.text(1)
        if device.isEmpty {
            target = .allDevices
        } else {
            do {
                target = .device(try DeviceId(device))
            } catch {
                throw row.failure(1, .outOfRange)
            }
        }
        code = WithheldCode(wireValue: try row.text(2))
        guard let index = UInt32(exactly: try row.int64(3)) else {
            throw row.failure(3, .outOfRange)
        }
        fromIndex = index
        reason = try row.code(KeyRefusalReason.self, 4)
        readableFrom = try row.optionalInt64(5).map { value throws(StoreFailure) in
            guard let readable = UInt32(exactly: value) else {
                throw row.failure(5, .outOfRange)
            }
            return readable
        }
    }
}

extension DeviceListState {
    /// Whether the last queries of the list failed.
    var isFailing: Bool {
        if case .failing = self { true } else { false }
    }
}

/// Reads one session's records.
private enum WithheldShareQuery: StoreQuery {
    /// By session.
    case ofSession

    /// The session ID.
    typealias Bindings = String
    /// One record.
    typealias Row = WithheldShare

    /// The SQL; the primary key's prefix serves it.
    var sql: StaticString {
        """
        SELECT user_nid, device_id, withheld_code, from_index, reason, readable_from FROM withheld_share
        WHERE session_id = ? ORDER BY user_nid, device_id
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Records one withheld device.
private enum WithheldShareWrite: StoreStatement {
    /// Insert, or replace the code, index and reason.
    case upsert

    /// Session, user, device ('' for all), code, first index and reason.
    typealias Bindings = Parameters<String, UserNid, String, String, Int64, KeyRefusalReason>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO withheld_share (session_id, user_nid, device_id, withheld_code, from_index, reason) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
        ON CONFLICT (session_id, user_nid, device_id) DO UPDATE
        SET withheld_code = excluded.withheld_code, from_index = excluded.from_index, reason = excluded.reason
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Writes one row unless the device already has one, which keeps the first message it missed.
private enum WithheldShareFirst: StoreStatement {
    /// The insert.
    case insert

    /// Session, user, device, code, first index, reason.
    typealias Bindings = Parameters<String, UserNid, String, String, Int64, KeyRefusalReason>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO withheld_share (session_id, user_nid, device_id, withheld_code, from_index, reason) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
        ON CONFLICT (session_id, user_nid, device_id) DO NOTHING
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes one record.
private enum WithheldShareDelete: StoreStatement {
    /// One device of one session ('' for a deferred user's row).
    case one

    /// Session, user and device.
    typealias Bindings = Parameters<String, UserNid, String>

    /// The SQL.
    var sql: StaticString { "DELETE FROM withheld_share WHERE session_id = ? AND user_nid = ? AND device_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes a record whose device got the key from at or before the first index it was owed.
private enum WithheldShareDeleteCovered: StoreStatement {
    /// One device of one session.
    case covered

    /// Session, user, device and the index the key goes from.
    typealias Bindings = Parameters<String, UserNid, String, Int64>

    /// The SQL.
    var sql: StaticString { "DELETE FROM withheld_share WHERE session_id = ?1 AND user_nid = ?2 AND device_id = ?3 AND from_index >= ?4" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Marks from which index a recorded device got the key, when that is after the first index it was owed.
private enum WithheldShareReadable: StoreStatement {
    /// One device of one session.
    case from

    /// Session, user, device and the index the key goes from.
    typealias Bindings = Parameters<String, UserNid, String, Int64>

    /// The SQL.
    var sql: StaticString {
        "UPDATE withheld_share SET readable_from = ?4 WHERE session_id = ?1 AND user_nid = ?2 AND device_id = ?3 AND from_index < ?4"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
