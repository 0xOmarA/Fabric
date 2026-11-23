package import FabricCore
package import FabricCrypto
package import FabricStore
package import FabricWork
internal import os

/// Unwedging of Olm channels (EI 1.15, C37, S10): an undecryptable Olm message from a peer device starts at
/// most one repair per peer per hour of homeserver time.
///
/// The trigger is the undecryptable message, not an existing broken session, so a repair also starts when no
/// session ever existed (matrix-rust-sdk#3427). The repair (`e2ee.repairChannel`) claims a key, creates a new
/// session, sends `m.dummy` over it so the peer gets a working channel back, and resets the peer device's key
/// shares of every active outbound Megolm session to `pending` with their original first index; once the dummy is
/// delivered, a share completion of each of those sessions sends the keys it missed over the new channel, with no send
/// of this account's needed (`queueResetShares`). Re-delivered messages never reach this point:
/// `olm_seen` filters them before decryption.
///
/// ```swift
/// let repair = ChannelRepair(creator: IntentCreator(kinds: registry))
/// _ = try repair.trigger(peer: senderKey, user: sender, at: context.serverTime, in: &txn)
/// ```
package struct ChannelRepair: Sendable {
    /// The least homeserver time between two repairs of one peer (S10).
    package static let interval = Duration.seconds(3_600)

    /// Creates the repair intents.
    private let creator: IntentCreator

    /// Repair creating intents through `creator`, whose registry holds `RepairChannelKind`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// Starts a repair of the channel to the device of `user` whose identity key is `peer`, unless one is in
    /// flight or the last started less than an hour of homeserver time before `now`.
    ///
    /// A repair is in flight only while the intent its row names is live (pending, awaiting observation or
    /// parked). The kind clears the name on its own successful endings, but the engine also ends repairs it
    /// fails (a rejected claim or send, a local fault) or that are cancelled, and those leave the name behind;
    /// reading liveness from the intent table keeps such a peer repairable after the hour.
    @discardableResult
    package func trigger(
        peer: Curve25519PublicKey, user: UserId, at now: Knowledge<ServerInstant>, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RepairDecision {
        guard case .known(let instant) = now else {
            Log.crypto.notice("olm channel repair postponed: no homeserver time for this batch")
            return .serverTimeUnknown
        }
        if let row = try txn.query(RepairQuery.read, peer.bytes).first {
            guard row.inFlight == nil else {
                return .inFlight
            }
            guard row.lastRepairAt.advanced(by: Self.interval) <= instant else {
                return .rateLimited
            }
        }
        let insertion = try creator.insert(
            NewIntent<RepairChannelKind>(
                id: IntentID.random(), payload: RepairChannelPayload(peer: peer, user: user, stage: .resolve),
                key: IdempotencyKey(kind: RepairChannelKind.id, natural: peer.bytes), source: .internalWork, dependencies: [],
                trace: TraceID.random()),
            in: &txn)
        switch insertion {
        case .inserted(let id):
            try txn.execute(RepairUpsert.upsert, Parameters(peer.bytes, instant.milliseconds, id.bytes), effect: .bookkeeping)
            Log.crypto.notice("olm channel repair scheduled for a peer device")
            return .scheduled(id)
        case .alreadyLive(let id), .alreadyPresent(let id):
            try txn.execute(RepairAdopt.adopt, Parameters(id.bytes, peer.bytes), effect: .bookkeeping)
            return .inFlight
        }
    }

    /// The last repair of `peer`.
    package static func lastRepair<Source: CryptoStateSource & ~Copyable>(
        of peer: Curve25519PublicKey, in source: borrowing Source
    ) throws(StoreFailure) -> RepairRecordLookup {
        guard let row = try source.query(RepairQuery.read, peer.bytes).first else {
            return .confirmedAbsent
        }
        return .found(RepairRecord(lastRepairAt: row.lastRepairAt, inFlight: row.inFlight.map(RepairActivity.inFlight) ?? .idle))
    }

    /// Ends the in-flight repair of `peer`; its time stays for the hourly limit.
    static func finish(peer: Curve25519PublicKey, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(RepairFinish.finish, peer.bytes, effect: .bookkeeping)
    }

    /// Resets the device's shares of every active outbound Megolm session to `pending` (EI 1.15).
    static func resetShares(of recipient: ToDeviceRecipient, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let nid) = try txn.lookup(recipient.user) else {
            return
        }
        try txn.execute(ShareReset.reset, Parameters(nid, recipient.device.rawValue), effect: .bookkeeping)
    }
}

extension ChannelRepair {
    /// Queues a share completion (`e2ee.completeShares`) of every room's active outbound session that owes `recipient`
    /// a key `resetShares` set back to `pending`, so the keys go out over the repaired channel at once rather than with
    /// this account's next send in each room. One completion per session at a time: a live one reads the rows when it
    /// runs. Returns how many sessions were queued; none where `creator` cannot create completions.
    static func queueResetShares(of recipient: ToDeviceRecipient, creator: IntentCreator, in txn: inout WriteTransaction)
        throws(StoreFailure) -> Int
    {
        guard case .interned(let nid) = try txn.lookup(recipient.user) else {
            return 0
        }
        let owed = try txn.query(ResetSessionsQuery.pending, Parameters(nid, recipient.device.rawValue))
        guard !owed.isEmpty else {
            return 0
        }
        guard creator.registers(CompleteSharesKind.self) else {
            Log.crypto.notice("olm channel repaired where no share completion can be created; the keys wait for the next send")
            return 0
        }
        var queued = 0
        for row in owed {
            guard let session = try? MegolmSessionId(row.session), let room = try? RoomId(row.room) else {
                continue
            }
            _ = try creator.insert(
                NewIntent<CompleteSharesKind>(
                    id: IntentID.random(), payload: CompleteSharesPayload(room: room, session: session, purpose: .roomEvent),
                    key: IdempotencyKey(kind: CompleteSharesKind.id, naturalText: "repair|" + row.session), source: .internalWork,
                    dependencies: [], trace: TraceID.random()),
                in: &txn)
            queued += 1
        }
        return queued
    }
}

/// Whether a repair started.
package enum RepairDecision: Sendable, Equatable {
    /// A repair intent with this ID was created.
    case scheduled(IntentID)
    /// A repair of this peer is in flight.
    case inFlight
    /// The last repair of this peer started less than an hour ago.
    case rateLimited
    /// The batch carried no homeserver time to measure the hour with.
    case serverTimeUnknown
}

/// What a transaction knows about a peer's repairs.
package enum RepairRecordLookup: Sendable, Equatable {
    /// A repair started at some point.
    case found(RepairRecord)
    /// None ever started.
    case confirmedAbsent
}

/// The `olm_repair` row of a peer.
package struct RepairRecord: Sendable, Equatable {
    /// When the last repair started, homeserver time.
    package let lastRepairAt: ServerInstant
    /// Whether it is still running.
    package let inFlight: RepairActivity

    /// A record from its parts.
    package init(lastRepairAt: ServerInstant, inFlight: RepairActivity) {
        self.lastRepairAt = lastRepairAt
        self.inFlight = inFlight
    }
}

/// Whether a repair runs.
package enum RepairActivity: Sendable, Equatable {
    /// The repair intent with this ID runs.
    case inFlight(IntentID)
    /// None runs.
    case idle
}

/// One `olm_repair` row, with its intent only while that intent is live.
private struct RepairRow: SQLRowDecodable, Sendable {
    /// `last_repair_at`.
    let lastRepairAt: ServerInstant
    /// `intent_id` when that intent is still live, absent when no repair runs.
    let inFlight: IntentID?

    /// Decodes `last_repair_at` and the live intent's ID.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        lastRepairAt = ServerInstant(milliseconds: try row.int64(0))
        let raw = try row.optionalBlob(1)
        do {
            inFlight = try raw.map { bytes throws(IdentifierLengthError) in try IntentID(bytes: bytes) }
        } catch {
            throw row.failure(1, .outOfRange)
        }
    }
}

/// Reads one peer's row, naming its repair intent only while the intent is pending (1), awaiting observation
/// (2) or parked (3): a failed or cancelled intent, or one whose row is gone, leaves no repair in flight.
private enum RepairQuery: StoreQuery {
    /// The read.
    case read

    /// The peer identity key.
    typealias Bindings = [UInt8]
    /// The row.
    typealias Row = RepairRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.last_repair_at, i.intent_id FROM olm_repair AS r
        LEFT JOIN intent AS i ON i.intent_id = r.intent_id AND i.state IN (1, 2, 3)
        WHERE r.peer_curve = ?
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Records a started repair.
private enum RepairUpsert: StoreStatement {
    /// The upsert.
    case upsert

    /// Peer, homeserver time and intent.
    typealias Bindings = Parameters<[UInt8], Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO olm_repair (peer_curve, last_repair_at, intent_id) VALUES (?, ?, ?)
        ON CONFLICT (peer_curve) DO UPDATE SET last_repair_at = excluded.last_repair_at, intent_id = excluded.intent_id
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Names the live repair intent of a peer whose row lost it.
private enum RepairAdopt: StoreStatement {
    /// The update.
    case adopt

    /// The live intent and the peer.
    typealias Bindings = Parameters<[UInt8], [UInt8]>

    /// The SQL.
    var sql: StaticString { "UPDATE olm_repair SET intent_id = ? WHERE peer_curve = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Ends a repair.
private enum RepairFinish: StoreStatement {
    /// The update.
    case finish

    /// The peer.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "UPDATE olm_repair SET intent_id = NULL WHERE peer_curve = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Resets a device's shares of active outbound sessions.
private enum ShareReset: StoreStatement {
    /// The update.
    case reset

    /// The user and device.
    typealias Bindings = Parameters<UserNid, String>

    /// The SQL: encrypted or sent shares of active sessions, and of replaced sessions still kept, become pending again,
    /// keeping `from_index`.
    var sql: StaticString {
        """
        UPDATE key_share SET state = 1, batch_id = NULL
        WHERE user_nid = ? AND device_id = ? AND state IN (2, 3)
          AND (session_id IN (SELECT session_id FROM outbound_megolm WHERE retirement = 1)
            OR session_id IN (SELECT session_id FROM retired_outbound))
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// One active outbound session that owes a device a pending share, with its room.
private struct ResetSessionRow: SQLRowDecodable, Sendable {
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

/// The active outbound sessions holding a pending share for one device.
private enum ResetSessionsQuery: StoreQuery {
    /// The read.
    case pending

    /// The user and device.
    typealias Bindings = Parameters<UserNid, String>
    /// One session and its room.
    typealias Row = ResetSessionRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT o.session_id, r.room_id FROM outbound_megolm AS o JOIN room_ref AS r ON r.room_nid = o.room_nid
        WHERE o.retirement = 1
          AND EXISTS (SELECT 1 FROM key_share AS k WHERE k.session_id = o.session_id AND k.user_nid = ?1 AND k.device_id = ?2 AND k.state = 1)
        UNION
        SELECT t.session_id, r.room_id FROM retired_outbound AS t JOIN room_ref AS r ON r.room_nid = t.room_nid
        WHERE EXISTS (SELECT 1 FROM key_share AS k WHERE k.session_id = t.session_id AND k.user_nid = ?1 AND k.device_id = ?2 AND k.state = 1)
        ORDER BY 1
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
