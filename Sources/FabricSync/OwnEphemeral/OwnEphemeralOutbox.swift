internal import FabricCore
internal import FabricJSON
package import FabricStore

/// The typing state the user last announced per room (`typing_outbox`, DC 5.6, 12.1 `sync.typing`).
///
/// It is the coalescing point between typing commands and the `sync.typing` intent, as `receipt_outbox` is for
/// receipts: every command overwrites the room's desired state and raises its revision, the intent freezes whatever
/// is desired when it prepares, and after the server acknowledged a revision it compares it with the newest one, so
/// one pending intent per room always ends at the latest state and never sends a state the user already replaced.
/// Rows are bookkeeping: no projection reads them.
enum TypingOutbox {
    /// Makes `typing` the room's desired state, one revision newer than the last.
    static func desire(_ typing: OwnTyping, room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(TypingOutboxDesire.overwrite, Parameters(room, typing), effect: .bookkeeping)
    }

    /// The room's desired state with its revision and the acknowledged revision, when the room has a row.
    static func row(room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> EphemeralOutboxRow<OwnTyping>? {
        try txn.query(TypingOutboxQuery.byRoom, Parameters(room)).first
    }

    /// Records that the server acknowledged `revision`; an older acknowledgement never lowers the recorded one.
    static func acknowledge(_ revision: OutboxRevision, room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(TypingOutboxSent.acknowledge, Parameters(revision.value, room), effect: .bookkeeping)
    }
}

/// The presence the user chose for the account (`presence_outbox`, one row, DC 12.1 `sync.presence`).
///
/// The coalescing point of presence commands and `sync.presence`, and the choice the app's `/sync` requests send as
/// `set_presence` (DC 6.3 step 2): without a row the user never chose, and the app is `online`.
package enum PresenceOutbox {
    /// Makes `presence` with `status` the desired choice, one revision newer than the last; a nil `presence` keeps the
    /// presence the row holds (`online` when there is none), and `.unchanged` keeps the status message the user last
    /// set or cleared, so the next request sends it again.
    static func desire(_ presence: OwnPresence?, status: PresenceStatusChoice, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(PresenceOutboxDesire.overwrite, Parameters(presence, status.sent, OwnPresence.online), effect: .bookkeeping)
    }

    /// The desired choice with its revision and the acknowledged revision, when the user ever chose.
    static func row(in txn: borrowing WriteTransaction) throws(StoreFailure) -> PresenceOutboxRow? {
        try txn.query(PresenceOutboxQuery.current, NoBindings()).first
    }

    /// The presence the user chose, read in a snapshot; `online` until the user chooses.
    package static func chosen(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> OwnPresence {
        try snapshot.query(PresenceOutboxQuery.current, NoBindings()).first?.row.desired ?? .online
    }

    /// The revision of the user's choice, read in a snapshot: it grows by one with every imported presence command, and
    /// is 0 until the first.
    package static func revision(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> OutboxRevision {
        try snapshot.query(PresenceOutboxQuery.current, NoBindings()).first?.row.revision ?? OutboxRevision(0)
    }

    /// The status message the user last set through Fabric, read in a snapshot; empty when none is set.
    package static func statusMessage(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String {
        try snapshot.query(PresenceOutboxQuery.current, NoBindings()).first?.status.sent ?? ""
    }

    /// Records that the server acknowledged `revision`; an older acknowledgement never lowers the recorded one.
    static func acknowledge(_ revision: OutboxRevision, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(PresenceOutboxSent.acknowledge, Parameters(revision.value), effect: .bookkeeping)
    }
}

/// The revision of an ephemeral outbox row: it grows by one with every command, so comparing two revisions tells
/// whether the user changed the value since a request froze it.
package struct OutboxRevision: Sendable, Hashable, Comparable {
    /// The stored integer.
    package let value: Int64

    /// The revision stored as `value`.
    package init(_ value: Int64) {
        self.value = value
    }

    /// Orders by the stored integer.
    package static func < (lhs: OutboxRevision, rhs: OutboxRevision) -> Bool {
        lhs.value < rhs.value
    }
}

/// One row of an ephemeral outbox: the desired value, its revision and the last acknowledged revision.
struct EphemeralOutboxRow<Value: PersistedCode>: Sendable, SQLRowDecodable {
    /// The desired value.
    let desired: Value
    /// Its revision.
    let revision: OutboxRevision
    /// What the server acknowledged last.
    let sent: OutboxAcknowledgement

    /// Decodes `desired, revision, sent_revision`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        desired = try row.code(Value.self, 0)
        revision = OutboxRevision(try row.int64(1))
        sent = try row.optionalInt64(2).map { OutboxAcknowledgement.acknowledged(OutboxRevision($0)) } ?? .nothing
    }

    /// Whether the desired revision still has to reach the server.
    var progress: OutboxProgress {
        switch sent {
        case .acknowledged(let sent) where sent >= revision: .upToDate
        case .acknowledged, .nothing: .newerDesired
        }
    }
}

/// What the server acknowledged of an ephemeral outbox row.
enum OutboxAcknowledgement: Sendable, Equatable {
    /// Nothing yet.
    case nothing
    /// This revision.
    case acknowledged(OutboxRevision)
}

/// Overwrites a room's desired typing state.
enum TypingOutboxDesire: StoreStatement {
    /// Insert, or overwrite the state one revision later.
    case overwrite

    /// Room, state.
    typealias Bindings = Parameters<RoomNid, OwnTyping>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO typing_outbox (room_nid, desired, revision, sent_revision) VALUES (?1, ?2, 1, NULL)
        ON CONFLICT (room_nid) DO UPDATE SET desired = excluded.desired, revision = typing_outbox.revision + 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per typing command.
    var heat: StatementHeat { .hot }
}

/// Records an acknowledged typing revision.
enum TypingOutboxSent: StoreStatement {
    /// Raise `sent_revision`.
    case acknowledge

    /// Revision, room.
    typealias Bindings = Parameters<Int64, RoomNid>

    /// The SQL; an older acknowledgement (a late retry) never lowers it.
    var sql: StaticString {
        "UPDATE typing_outbox SET sent_revision = ?1 WHERE room_nid = ?2 AND (sent_revision IS NULL OR sent_revision < ?1)"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per acknowledged request.
    var heat: StatementHeat { .hot }
}

/// Reads `typing_outbox`.
enum TypingOutboxQuery: StoreQuery {
    /// By room.
    case byRoom

    /// The room.
    typealias Bindings = Parameters<RoomNid>
    /// The row.
    typealias Row = EphemeralOutboxRow<OwnTyping>

    /// The SQL.
    var sql: StaticString { "SELECT desired, revision, sent_revision FROM typing_outbox WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per intent step.
    var heat: StatementHeat { .hot }
}

/// Overwrites the desired presence choice.
enum PresenceOutboxDesire: StoreStatement {
    /// Insert, or overwrite the choice one revision later; a choice without a presence keeps the stored one, and one
    /// that leaves the status message keeps the stored message.
    case overwrite

    /// The choice, absent when it keeps the presence; the `status_msg` it sends, absent when it leaves the message; and
    /// the presence a first row takes when the choice keeps the presence (`online`, the user never chose).
    typealias Bindings = Parameters<OwnPresence?, String?, OwnPresence>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO presence_outbox (id, desired, revision, sent_revision, status) VALUES (1, COALESCE(?1, ?3), 1, NULL, ?2)
        ON CONFLICT (id) DO UPDATE SET
          desired = COALESCE(?1, presence_outbox.desired), status = COALESCE(excluded.status, presence_outbox.status),
          revision = presence_outbox.revision + 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Records an acknowledged presence revision.
enum PresenceOutboxSent: StoreStatement {
    /// Raise `sent_revision`.
    case acknowledge

    /// The revision.
    typealias Bindings = Parameters<Int64>

    /// The SQL; an older acknowledgement never lowers it.
    var sql: StaticString {
        "UPDATE presence_outbox SET sent_revision = ?1 WHERE id = 1 AND (sent_revision IS NULL OR sent_revision < ?1)"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads `presence_outbox`.
enum PresenceOutboxQuery: StoreQuery {
    /// The one row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = PresenceOutboxRow

    /// The SQL.
    var sql: StaticString { "SELECT desired, revision, sent_revision, status FROM presence_outbox WHERE id = 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The presence row: the choice, its revisions and what it does to the status message.
struct PresenceOutboxRow: Sendable, SQLRowDecodable {
    /// The choice with its revision and acknowledgement.
    let row: EphemeralOutboxRow<OwnPresence>
    /// What the choice does to the status message.
    let status: PresenceStatusChoice

    /// Decodes `desired, revision, sent_revision, status`; a stored status that is not a valid message is a corrupt row.
    init(row cursor: borrowing RowCursor) throws(StoreFailure) {
        row = try EphemeralOutboxRow(row: cursor)
        let stored = try cursor.optionalText(3)
        do throws(JSONDecodingError) {
            status = try PresenceStatusChoice(sent: stored)
        } catch {
            throw cursor.failure(3, .outOfRange)
        }
    }
}
