package import FabricCore
package import FabricStore
package import FabricVoIP

/// One `notify_ring` row (PN 1.9).
struct RingRow: Sendable, Equatable, SQLRowDecodable {
    /// The room.
    let room: RoomNid
    /// The opaque call ID, byte-exact.
    let callId: String
    /// The invite event.
    let invite: EventNid
    /// The invite's declared lifetime.
    let lifetimeMilliseconds: Int64
    /// When the ring ends on the homeserver's clock, when that clock was known.
    let end: RingEnd
    /// The ring's state.
    let state: RingState
    /// How it ended, for ended rings.
    let outcome: RingOutcome?

    /// Decodes the columns of `RingQuery`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.roomNid(0)
        callId = try row.text(1)
        guard let invite = try row.optionalEventNid(2) else {
            throw row.failure(2, .outOfRange)
        }
        self.invite = invite
        lifetimeMilliseconds = try row.int64(3)
        switch (try row.code(RingEndBasis.self, 4), try row.optionalInt64(5)) {
        case (.homeserverClock, let at?): end = .at(ServerInstant(milliseconds: at))
        case (.unknown, nil): end = .unknown
        default: throw row.failure(4, .outOfRange)
        }
        state = try row.code(RingState.self, 6)
        switch (state, try row.optionalInt64(7)) {
        case (.ended, let code?):
            guard let outcome = RingOutcome(rawValue: code) else {
                throw row.failure(7, .unknownCode(code))
            }
            self.outcome = outcome
        case (.ringing, nil), (.waiting, nil): outcome = nil
        default: throw row.failure(7, .outOfRange)
        }
    }

    /// A row from its parts.
    init(room: RoomNid, callId: String, invite: EventNid, lifetimeMilliseconds: Int64, end: RingEnd, state: RingState, outcome: RingOutcome?) {
        self.room = room
        self.callId = callId
        self.invite = invite
        self.lifetimeMilliseconds = lifetimeMilliseconds
        self.end = end
        self.state = state
        self.outcome = outcome
    }
}

/// Where a ring's end is known.
enum RingEnd: Sendable, Equatable {
    /// At this instant on the homeserver's clock.
    case at(ServerInstant)
    /// Unknown: the homeserver's clock was not known when it started.
    case unknown
}

/// Reads rings.
enum RingQuery: StoreQuery {
    /// By room and call ID.
    case byCall

    /// Room and call ID.
    typealias Bindings = Parameters<RoomNid, String>
    /// The row.
    typealias Row = RingRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT room_nid, call_id, invite_nid, lifetime_ms, end_basis, ends_at, state, outcome FROM notify_ring
        WHERE room_nid = ?1 AND call_id = ?2
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs per changed call.
    var heat: StatementHeat { .hot }
}

/// Reads the open rings (ringing or waiting), for the deadlines of a new owner.
enum OpenRingsQuery: StoreQuery {
    /// Every open ring.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = RingRow

    /// The SQL; served by `notify_ring_open`.
    var sql: StaticString {
        "SELECT room_nid, call_id, invite_nid, lifetime_ms, end_basis, ends_at, state, outcome FROM notify_ring WHERE state IN (1, 2)"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Writes rings.
enum RingWrite: StoreStatement {
    /// Inserts or replaces a ring.
    case upsert

    /// Every column.
    typealias Bindings = Parameters<RoomNid, String, EventNid, Int64, RingEndBasis, Int64?, RingState, RingOutcome?>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO notify_ring (room_nid, call_id, invite_nid, lifetime_ms, end_basis, ends_at, state, outcome)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
        ON CONFLICT (room_nid, call_id) DO UPDATE SET invite_nid = excluded.invite_nid, lifetime_ms = excluded.lifetime_ms,
          end_basis = excluded.end_basis, ends_at = excluded.ends_at, state = excluded.state, outcome = excluded.outcome
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs per ring decision.
    var heat: StatementHeat { .hot }
}

/// One `notify_alert` row (PN 1.7.3).
struct AlertRow: Sendable, Equatable, SQLRowDecodable {
    /// The key.
    let key: AlertKey
    /// The room, for kinds that name one.
    let room: RoomNid?
    /// The current generation.
    let generation: Int64
    /// Its state.
    let state: AlertState
    /// When this generation was presented, on the homeserver's clock.
    let shownAt: ServerInstant
    /// When a verification request expires.
    let expiresAt: ServerInstant?

    /// Decodes the columns of `AlertQuery`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try AlertKey(bytes: try row.blob(0))
        let kind = try row.code(AlertKind.self, 1)
        guard kind == key.kind else {
            throw row.failure(1, .outOfRange)
        }
        let roomValue = try row.optionalInt64(2)
        switch (kind, roomValue) {
        case (.verificationRequest, nil): room = nil
        case (.responseNotSent, let value?), (.quarantinedActivity, let value?):
            guard let nid = try? RoomNid(value) else {
                throw row.failure(2, .outOfRange)
            }
            room = nid
        default: throw row.failure(2, .outOfRange)
        }
        generation = try row.int64(3)
        state = try row.code(AlertState.self, 4)
        shownAt = ServerInstant(milliseconds: try row.int64(5))
        let expires = try row.optionalInt64(6)
        switch (kind, expires) {
        case (.verificationRequest, let value?): expiresAt = ServerInstant(milliseconds: value)
        case (.responseNotSent, nil), (.quarantinedActivity, nil): expiresAt = nil
        default: throw row.failure(6, .outOfRange)
        }
    }

    /// A row from its parts.
    init(key: AlertKey, room: RoomNid?, generation: Int64, state: AlertState, shownAt: ServerInstant, expiresAt: ServerInstant?) {
        self.key = key
        self.room = room
        self.generation = generation
        self.state = state
        self.shownAt = shownAt
        self.expiresAt = expiresAt
    }
}

/// Reads alerts.
enum AlertQuery: StoreQuery {
    /// By key.
    case byKey

    /// The key bytes.
    typealias Bindings = [UInt8]
    /// The row.
    typealias Row = AlertRow

    /// The SQL.
    var sql: StaticString {
        "SELECT alert_key, kind, room_nid, generation, state, shown_at, expires_at FROM notify_alert WHERE alert_key = ?1"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs per alert decision.
    var heat: StatementHeat { .hot }
}

/// Reads the shown verification alerts, for the deadlines of a new owner.
enum ShownExpiringAlertsQuery: StoreQuery {
    /// Shown alerts with an expiry.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = AlertRow

    /// The SQL.
    var sql: StaticString {
        "SELECT alert_key, kind, room_nid, generation, state, shown_at, expires_at FROM notify_alert WHERE state = 1 AND expires_at IS NOT NULL"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Writes alerts.
enum AlertWrite: StoreStatement {
    /// Inserts or replaces an alert.
    case upsert

    /// Every column.
    typealias Bindings = Parameters<[UInt8], AlertKind, Int64?, Int64, AlertState, Int64, Int64?>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO notify_alert (alert_key, kind, room_nid, generation, state, shown_at, expires_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
        ON CONFLICT (alert_key) DO UPDATE SET kind = excluded.kind, room_nid = excluded.room_nid, generation = excluded.generation,
          state = excluded.state, shown_at = excluded.shown_at, expires_at = excluded.expires_at
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs per alert decision.
    var heat: StatementHeat { .hot }
}

/// Stores rings and alerts with the ledger's effect.
enum RingAlertStore {
    /// Writes `ring`.
    static func write(_ ring: RingRow, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let basis: RingEndBasis
        let endsAt: Int64?
        switch ring.end {
        case .at(let instant):
            basis = .homeserverClock
            endsAt = instant.milliseconds
        case .unknown:
            basis = .unknown
            endsAt = nil
        }
        try txn.execute(
            RingWrite.upsert, Parameters(ring.room, ring.callId, ring.invite, ring.lifetimeMilliseconds, basis, endsAt, ring.state, ring.outcome),
            effect: CandidateStore.effect(roomId))
    }

    /// Writes `alert`.
    static func write(_ alert: AlertRow, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            AlertWrite.upsert,
            Parameters(
                alert.key.bytes, alert.key.kind, alert.room?.value, alert.generation, alert.state, alert.shownAt.milliseconds,
                alert.expiresAt?.milliseconds),
            effect: .changes([.notificationLedger: [.account]]))
    }
}

/// A ring the notification ledger holds open (ringing or a silent call-waiting alert), as another part of the app reads
/// it: the in-app ring at launch presents exactly the invites the system ring still rings for (spec `voip_events.md`
/// "Call Event Liveness": a still-valid invite found on startup is signalled once a sync completed).
package struct OpenRing: Sendable, Equatable {
    /// The call.
    package let call: CallKey
    /// Its invite event.
    package let invite: EventNid

    /// A ring from its parts.
    package init(call: CallKey, invite: EventNid) {
        self.call = call
        self.invite = invite
    }
}

/// Reads the notification ledger's open rings.
package enum LedgerRings {
    /// Every open ring of the account's store; a ring whose room or call ID cannot be read back is left out.
    package static func open(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [OpenRing] {
        var rings: [OpenRing] = []
        for row in try snapshot.query(OpenRingsQuery.all, NoBindings()) {
            guard case .interned(let room) = try snapshot.identifier(of: row.room), let call = try? CallID(row.callId) else {
                continue
            }
            rings.append(OpenRing(call: CallKey(room: room, call: call), invite: row.invite))
        }
        return rings
    }
}
