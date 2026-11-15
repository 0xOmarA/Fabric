internal import FabricAccount
internal import FabricStore

// The statements of the host's store probes (`HostProbes`): read-only queries over the tables the backbone tests
// inspect, each prepared in the reader snapshot of one probe.

/// One main-sequence event.
struct TimelineRow: SQLRowDecodable, Sendable {
    /// The event ID.
    let event: String
    /// The envelope type.
    let type: String
    /// The interned nid.
    let nid: Int64

    /// Decodes `event_id, type, event_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.text(0)
        type = try row.text(1)
        nid = try row.int64(2)
    }
}

/// A room's main sequence in order.
enum TimelineProbe: StoreQuery {
    /// By room ID.
    case main

    /// The room ID.
    typealias Bindings = String
    /// One event.
    typealias Row = TimelineRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT er.event_id, e.type, ti.event_nid FROM timeline_item AS ti
        JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id AND ts.role = 1
        JOIN room_ref AS r ON r.room_nid = ts.room_nid
        JOIN event_ref AS er ON er.event_nid = ti.event_nid
        JOIN event AS e ON e.event_nid = ti.event_nid
        WHERE r.room_id = ?1 AND ti.kind = 1
        ORDER BY ti.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The ownership row.
struct OwnershipRow: SQLRowDecodable, Sendable {
    /// The generation.
    let generation: Int64
    /// The holder's role.
    let role: String
    /// The holder's pid.
    let pid: Int64

    /// Decodes `generation, holder_role, holder_pid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        generation = try row.int64(0)
        role = try row.text(1)
        pid = try row.int64(2)
    }
}

/// The ownership row's query.
enum OwnershipProbe: StoreQuery {
    /// The one row.
    case row

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = OwnershipRow

    /// The SQL.
    var sql: StaticString { "SELECT generation, holder_role, holder_pid FROM ownership WHERE id = 1" }
    /// `core`.
    var module: SchemaModuleID { .core }
}

/// One intent.
struct IntentRow: SQLRowDecodable, Sendable {
    /// The kind.
    let kind: String
    /// The state code.
    let state: Int64
    /// The attempts.
    let attempts: Int64
    /// The step.
    let step: String
    /// The class name of the current step's last failure, if any.
    let lastFailure: String?
    /// The transmission marker's state (`intent_transmission`), absent when the intent has none.
    let transmission: Int64?

    /// Decodes `kind, state, attempts, step, last_failure, transmission state`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        kind = try row.text(0)
        state = try row.int64(1)
        attempts = try row.int64(2)
        step = try row.text(3)
        lastFailure = try row.optionalText(4)
        transmission = try row.optionalInt64(5)
    }
}

/// Every intent.
enum IntentProbe: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One intent.
    typealias Row = IntentRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT intent.kind, intent.state, intent.attempts, intent.step, intent.last_failure, intent_transmission.state
        FROM intent LEFT JOIN intent_transmission ON intent_transmission.intent_id = intent.intent_id
        ORDER BY intent.created_commit
        """
    }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}

/// One queued send.
struct OutgoingRow: SQLRowDecodable, Sendable {
    /// The transaction ID.
    let transaction: String
    /// The phase code.
    let phase: Int64

    /// Decodes `txn_id, phase`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        transaction = try row.text(0)
        phase = try row.int64(1)
    }
}

/// A room's send queue.
enum OutgoingProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// One item.
    typealias Row = OutgoingRow

    /// The SQL.
    var sql: StaticString {
        "SELECT o.txn_id, o.phase FROM outgoing AS o JOIN room_ref AS r ON r.room_nid = o.room_nid WHERE r.room_id = ?1 ORDER BY o.lane_seq"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The import tombstones.
enum ImportedProbe: StoreQuery {
    /// Their command IDs.
    case ids

    /// No parameters.
    typealias Bindings = NoBindings
    /// One command ID.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT command_id FROM imported_command ORDER BY imported_commit, command_id" }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}

/// One inbound Megolm session.
struct InboundSessionRow: SQLRowDecodable, Sendable {
    /// The session ID.
    let session: String
    /// The first index EI can decrypt.
    let firstIndex: Int64
    /// The best provenance's payload as stored (`{"source": "retiredStore"}` for a salvaged copy, EI 1.11, 1.21).
    let provenance: String
    /// Whether a backup holds the copy (`backed_up_gen` is not NULL).
    let backedUp: Bool

    /// Decodes `session_id, first_index, provenance_ref, backed_up_gen IS NOT NULL`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        session = try row.text(0)
        firstIndex = try row.int64(1)
        provenance = String(decoding: try row.blob(2), as: UTF8.self)
        backedUp = try row.int64(3) != 0
    }
}

/// Every inbound Megolm session.
enum InboundSessionProbe: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One session.
    typealias Row = InboundSessionRow

    /// The SQL.
    var sql: StaticString {
        "SELECT session_id, first_index, provenance_ref, backed_up_gen IS NOT NULL FROM inbound_megolm ORDER BY session_nid"
    }
    /// `e2ee`.
    var module: SchemaModuleID { SchemaModuleID("e2ee") }
}

/// The outbound key shares.
enum KeyShareProbe: StoreQuery {
    /// The `ShareState` code of every row.
    case states

    /// No parameters.
    typealias Bindings = NoBindings
    /// One state code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT state FROM key_share ORDER BY session_id, user_nid, device_id" }
    /// `e2ee`.
    var module: SchemaModuleID { SchemaModuleID("e2ee") }
}

/// Counts and codes of one room.
enum RoomCountProbe: StoreQuery {
    /// Every `room_member` row.
    case members
    /// The rows with membership `join`.
    case joined
    /// The `room_health` state.
    case health
    /// `room_meta.own_membership`: the user's own membership as this store holds it (DC 9.1), which a lazy server's
    /// missing member events never hide, since the section of the sync response carries it.
    case own
    /// `server_hint.joined_count`: the server's `m.joined_member_count`, when it sent one, which counts the members a
    /// lazy server withholds.
    case serverJoined
    /// `room_unread.marked_unread` of the main timeline's row.
    case markedUnread

    /// The room ID.
    typealias Bindings = String
    /// A count or a code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .members: "SELECT COUNT(*) FROM room_member AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1"
        case .joined:
            "SELECT COUNT(*) FROM room_member AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1 AND m.membership = 1"
        case .health: "SELECT h.state FROM room_health AS h JOIN room_ref AS r ON r.room_nid = h.room_nid WHERE r.room_id = ?1"
        case .own: "SELECT m.own_membership FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1"
        case .serverJoined:
            "SELECT h.joined_count FROM server_hint AS h JOIN room_ref AS r ON r.room_nid = h.room_nid WHERE r.room_id = ?1 AND h.joined_count IS NOT NULL"
        case .markedUnread:
            "SELECT u.marked_unread FROM room_unread AS u JOIN room_ref AS r ON r.room_nid = u.room_nid WHERE r.room_id = ?1 AND u.thread = 2"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's coverage codes.
enum RoomTextProbe: StoreQuery {
    /// `member|state`.
    case coverage

    /// The room ID.
    typealias Bindings = String
    /// The codes.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT m.member_coverage || '|' || m.state_coverage FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The bootstrap plan.
enum PlanProbe: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One state code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT state FROM bootstrap_plan ORDER BY priority" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The main-sequence items holding one event.
enum PlacementProbe: StoreQuery {
    /// Their count.
    case count

    /// The event nid.
    typealias Bindings = Int64
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT COUNT(*) FROM timeline_item AS ti
        JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id AND ts.role = 1
        WHERE ti.event_nid = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One row of `retired_salvage` (EI 1.5).
struct SalvageProbeRow: SQLRowDecodable, Sendable {
    /// The retired store's account key.
    let source: String
    /// The cursor.
    let after: Int64
    /// `SalvageState`'s code: 1 running, 2 done, 3 unreadable.
    let state: Int64
    /// Sessions stored or improved.
    let merged: Int64

    /// Decodes `source_key, after_session, state, merged`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        source = try row.text(0)
        after = try row.int64(1)
        state = try row.int64(2)
        merged = try row.int64(3)
    }
}

/// The salvage rows.
enum SalvageProbe: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = SalvageProbeRow

    /// The SQL.
    var sql: StaticString { "SELECT source_key, after_session, state, merged FROM retired_salvage ORDER BY source_key" }
    /// `e2ee`.
    var module: SchemaModuleID { SchemaModuleID("e2ee") }
}

/// One identity pin with its user.
struct PinProbeRow: SQLRowDecodable, Sendable {
    /// The pinned user.
    let user: String
    /// `PinState`'s code: 1 pinned, 2 verified, 3 changed, 4 verified then changed.
    let state: Int64
    /// The pinned master key.
    let masterKey: [UInt8]

    /// Decodes `user_id, state, master_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        user = try row.text(0)
        state = try row.int64(1)
        masterKey = try row.blob(2)
    }
}

/// Every identity pin.
enum PinProbe: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One pin.
    typealias Row = PinProbeRow

    /// The SQL.
    var sql: StaticString {
        "SELECT u.user_id, p.state, p.master_key FROM identity_pin AS p JOIN user_ref AS u ON u.user_nid = p.user_nid ORDER BY u.user_id"
    }
    /// `e2ee`.
    var module: SchemaModuleID { SchemaModuleID("e2ee") }
}

/// The held-signature refusals.
enum RefusalProbe: StoreQuery {
    /// Their count.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM held_signature_refusal" }
    /// `e2ee`.
    var module: SchemaModuleID { SchemaModuleID("e2ee") }
}

/// One incoming secret request with what deciding it waits on.
struct SecretRequestProbeRow: SQLRowDecodable, Sendable {
    /// The requesting device.
    let requester: String
    /// `IncomingState`'s code: 1 open, 2 answered, 3 refused, 4 cancelled.
    let state: Int64
    /// The own user's device list state code (`DeviceListState`: 2 fresh), 0 when untracked.
    let ownList: Int64
    /// The open verification flows with the requester.
    let openFlows: Int64

    /// Decodes `requester, state, list_state, open_flows`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        requester = try row.text(0)
        state = try row.int64(1)
        ownList = try row.int64(2)
        openFlows = try row.int64(3)
    }
}

/// The incoming secret requests (EI 1.24 "Answering secret requests").
enum SecretRequestProbe: StoreQuery {
    /// All rows, for the account's user.
    case all

    /// The account's user ID.
    typealias Bindings = String
    /// One request.
    typealias Row = SecretRequestProbeRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.requester, r.state,
          coalesce((SELECT t.list_state FROM tracked_user AS t JOIN user_ref AS u ON u.user_nid = t.user_nid WHERE u.user_id = ?1), 0),
          (SELECT count(*) FROM verification_flow AS f JOIN user_ref AS u ON u.user_nid = f.peer_user_nid
            WHERE u.user_id = ?1 AND f.peer_device = r.requester AND f.outcome IS NULL)
        FROM incoming_request AS r WHERE r.kind = 2 ORDER BY r.requester, r.request_id
        """
    }
    /// `e2ee`.
    var module: SchemaModuleID { SchemaModuleID("e2ee") }
}

/// One outgoing secret request.
struct OwnSecretRequestRow: SQLRowDecodable, Sendable {
    /// The secret's name.
    let name: String
    /// `RequestState`'s code: 1 pending, 2 sent, 3 fulfilled, 4 cancelled.
    let state: Int64

    /// Decodes `secret_name, state`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        name = try row.text(0)
        state = try row.int64(1)
    }
}

/// The outgoing secret requests (EI 1.24 step 2).
enum OwnSecretRequestProbe: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One request.
    typealias Row = OwnSecretRequestRow

    /// The SQL.
    var sql: StaticString { "SELECT secret_name, state FROM secret_request ORDER BY secret_name" }
    /// `e2ee`.
    var module: SchemaModuleID { SchemaModuleID("e2ee") }
}

/// The usages of the private keys this device holds.
enum HeldKeyProbe: StoreQuery {
    /// All rows.
    case usages

    /// No parameters.
    typealias Bindings = NoBindings
    /// One usage code (`PrivateKeyUsage`).
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT usage FROM private_key ORDER BY usage" }
    /// `e2ee`.
    var module: SchemaModuleID { SchemaModuleID("e2ee") }
}

/// One stored device with its user.
struct DeviceProbeRow: SQLRowDecodable, Sendable {
    /// The user.
    let user: String
    /// The device.
    let device: String

    /// Decodes `user_id, device_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        user = try row.text(0)
        device = try row.text(1)
    }
}

/// Every stored device (EI 1.14).
enum DeviceProbe: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One device.
    typealias Row = DeviceProbeRow

    /// The SQL.
    var sql: StaticString {
        "SELECT u.user_id, d.device_id FROM device AS d JOIN user_ref AS u ON u.user_nid = d.user_nid ORDER BY u.user_id, d.device_id"
    }
    /// `e2ee`.
    var module: SchemaModuleID { SchemaModuleID("e2ee") }
}

/// The counts and codes of the `guest` probe (EI 1.36, DC 9.10).
enum GuestProbe: StoreQuery {
    /// `credentials.access`.
    case access
    /// `identity_binding.gate_basis`.
    case gateBasis
    /// The `direct_held` rows.
    case directHeld
    /// The receipt-outbox rows ahead of what was sent.
    case heldMarkers

    /// No parameters.
    typealias Bindings = NoBindings
    /// The code or count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .access: "SELECT access FROM credentials WHERE id = 1"
        case .gateBasis: "SELECT gate_basis FROM identity_binding WHERE id = 1"
        case .directHeld: "SELECT count(*) FROM direct_held"
        case .heldMarkers: "SELECT count(*) FROM receipt_outbox WHERE sent_key IS NULL OR desired_key > sent_key"
        }
    }
    /// `account` for the credentials and the binding, `sync` for the rest.
    var module: SchemaModuleID {
        switch self {
        case .access, .gateBasis: .account
        case .directHeld, .heldMarkers: .sync
        }
    }
}

/// The retired guest stores `sync.carryHeld` recorded (DC 9.10).
enum CarriedProbe: StoreQuery {
    /// Their keys.
    case keys

    /// No parameters.
    typealias Bindings = NoBindings
    /// One account key.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT account_key FROM carried_from ORDER BY account_key" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
