internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricStore
internal import FabricSync

/// The store reads the `probe` control line answers (the system tests' view into an account store, which only a
/// process holding the sealing key can read): each runs in one reader snapshot of the account and returns plain JSON.
///
/// | Probe | Answer |
/// |---|---|
/// | `position` | `{"token", "lifecycle", "commitSeq"}`: the stored `next_batch` (or `null`), the store's lifecycle and commit counter |
/// | `ownership` | `{"generation", "holderRole", "holderPid"}`: the row the last acquisition wrote |
/// | `timeline` | `{"events": [{"event", "type", "body"}]}`: the room's main sequence in order, with EI's decrypted body (`null` when none is stored) |
/// | `intents` | `{"intents": [{"kind", "state", "attempts"}]}`: every live intent |
/// | `outgoing` | `{"items": [{"transaction", "phase"}]}`: the room's send queue in lane order |
/// | `imported` | `{"count"}`: the import tombstones |
/// | `megolmSessions` | `{"sessions": [{"session", "firstIndex"}]}`: every inbound Megolm session EI stored |
enum HostProbes {
    /// The answer of probe `name` with `arguments`, read in `snapshot`.
    static func answer(_ probe: HostProbe, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        switch probe {
        case .position: try position(snapshot)
        case .ownership: try ownership(snapshot)
        case .timeline(let room): try timeline(of: room, snapshot)
        case .intents: try intents(snapshot)
        case .outgoing(let room): try outgoing(of: room, snapshot)
        case .imported: ["count": .number(JSONNumber(try snapshot.query(ImportedProbe.count, NoBindings()).first ?? 0))]
        case .megolmSessions: try megolmSessions(snapshot)
        }
    }

    /// The stream position, lifecycle and commit counter.
    private static func position(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let meta = try snapshot.storeMeta()
        let token: JSONValue
        if case .stored(let record) = try snapshot.streamPosition(), case .streaming(let value) = record.phase {
            token = .string(value.rawValue)
        } else {
            token = .null
        }
        return [
            "token": token, "lifecycle": .string(String(describing: meta.lifecycle)), "commitSeq": .number(JSONNumber(meta.commitSeq.value)),
        ]
    }

    /// The ownership row.
    private static func ownership(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        guard let row = try snapshot.query(OwnershipProbe.row, NoBindings()).first else {
            return .null
        }
        return ["generation": .number(JSONNumber(row.generation)), "holderRole": .string(row.role), "holderPid": .number(JSONNumber(row.pid))]
    }

    /// The room's main sequence with decrypted bodies.
    private static func timeline(of room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let reader = DecryptedPayloadReader()
        var events: [JSONValue] = []
        for row in try snapshot.query(TimelineProbe.main, room.rawValue) {
            var body = JSONValue.null
            if let nid = try? EventNid(row.nid), case .decrypted(let decrypted) = try reader.read(nid, in: snapshot),
                let contents = try? decrypted.payload.contents(),
                let text = try? contents.content.document().root.decode(String.self, at: "body")
            {
                body = .string(text)
            }
            events.append(["event": .string(row.event), "type": .string(row.type), "body": body])
        }
        return ["events": .array(events)]
    }

    /// Every live intent.
    private static func intents(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let rows = try snapshot.query(IntentProbe.all, NoBindings())
        return [
            "intents": .array(
                rows.map { row in
                    ["kind": .string(row.kind), "state": .number(JSONNumber(row.state)), "attempts": .number(JSONNumber(row.attempts))]
                })
        ]
    }

    /// Every inbound Megolm session.
    private static func megolmSessions(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let rows = try snapshot.query(InboundSessionProbe.all, NoBindings())
        return ["sessions": .array(rows.map { row in ["session": .string(row.session), "firstIndex": .number(JSONNumber(row.firstIndex))] })]
    }

    /// The room's send queue.
    private static func outgoing(of room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let rows = try snapshot.query(OutgoingProbe.ofRoom, room.rawValue)
        return ["items": .array(rows.map { row in ["transaction": .string(row.transaction), "phase": .number(JSONNumber(row.phase))] })]
    }
}

/// One probe a `probe` line names.
enum HostProbe: Sendable {
    /// The stream position.
    case position
    /// The ownership row.
    case ownership
    /// A room's main sequence.
    case timeline(RoomId)
    /// The live intents.
    case intents
    /// A room's send queue.
    case outgoing(RoomId)
    /// The import tombstones.
    case imported
    /// The inbound Megolm sessions.
    case megolmSessions

    /// The probe of a `probe` line's arguments: `{"probe": name, "room": id}`.
    init(arguments: JSONView) throws(ControlFailure) {
        let name: String
        do {
            name = try arguments.decode(String.self, at: "probe")
        } catch {
            throw .badRequest("probe needs a probe name")
        }
        switch name {
        case "position": self = .position
        case "ownership": self = .ownership
        case "timeline": self = .timeline(try Self.room(arguments))
        case "intents": self = .intents
        case "outgoing": self = .outgoing(try Self.room(arguments))
        case "imported": self = .imported
        case "megolmSessions": self = .megolmSessions
        default: throw .badRequest("unknown probe \(name)")
        }
    }

    /// The room argument.
    private static func room(_ arguments: JSONView) throws(ControlFailure) -> RoomId {
        do {
            return try arguments.decode(RoomId.self, at: "room")
        } catch {
            throw .badRequest("the probe needs a room")
        }
    }
}

/// One main-sequence event.
private struct TimelineRow: SQLRowDecodable, Sendable {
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
private enum TimelineProbe: StoreQuery {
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
private struct OwnershipRow: SQLRowDecodable, Sendable {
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
private enum OwnershipProbe: StoreQuery {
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
private struct IntentRow: SQLRowDecodable, Sendable {
    /// The kind.
    let kind: String
    /// The state code.
    let state: Int64
    /// The attempts.
    let attempts: Int64

    /// Decodes `kind, state, attempts`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        kind = try row.text(0)
        state = try row.int64(1)
        attempts = try row.int64(2)
    }
}

/// Every intent.
private enum IntentProbe: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One intent.
    typealias Row = IntentRow

    /// The SQL.
    var sql: StaticString { "SELECT kind, state, attempts FROM intent ORDER BY created_commit" }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}

/// One queued send.
private struct OutgoingRow: SQLRowDecodable, Sendable {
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
private enum OutgoingProbe: StoreQuery {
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
private enum ImportedProbe: StoreQuery {
    /// Their count.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM imported_command" }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}

/// One inbound Megolm session.
private struct InboundSessionRow: SQLRowDecodable, Sendable {
    /// The session ID.
    let session: String
    /// The first index EI can decrypt.
    let firstIndex: Int64

    /// Decodes `session_id, first_index`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        session = try row.text(0)
        firstIndex = try row.int64(1)
    }
}

/// Every inbound Megolm session.
private enum InboundSessionProbe: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One session.
    typealias Row = InboundSessionRow

    /// The SQL.
    var sql: StaticString { "SELECT session_id, first_index FROM inbound_megolm ORDER BY session_nid" }
    /// `e2ee`.
    var module: SchemaModuleID { SchemaModuleID("e2ee") }
}
