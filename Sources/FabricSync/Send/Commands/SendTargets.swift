package import FabricCore
package import FabricJSON
internal import FabricStore
package import FabricWork

/// What an outgoing item relates to (DC 3.4 `outgoing.target_kind`, 12.2).
///
/// A relation to an item that is still outgoing names its transaction ID; the dependent intent waits for the
/// target's intent (`mustSucceedFirst`) and resolves the event ID in its `prepare` step.
///
/// JSON form `{"target": "none"}`, `{"target": "event", "event": id}` or `{"target": "pending", "txn": id}`.
package enum SendTarget: Sendable, Hashable, JSONCodable {
    /// No relation.
    case none
    /// A stored event.
    case event(EventId)
    /// Another outgoing item, by its transaction ID.
    case pending(TransactionId)

    /// The event a stored target names, for the relations index's marks.
    var storedEvent: EventId? {
        switch self {
        case .event(let event): event
        case .none, .pending: nil
        }
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "target") {
        case "none": self = .none
        case "event": self = .event(try json.decode(EventId.self, at: "event"))
        case "pending": self = .pending(try json.decode(TransactionId.self, at: "txn"))
        default: throw SendText.violation("sync.send.target")
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .none: ["target": "none"]
        case .event(let event): ["target": "event", "event": event.jsonValue()]
        case .pending(let transaction): ["target": "pending", "txn": transaction.jsonValue()]
        }
    }
}

/// The timeline an outgoing item is sent into; kept on the row so the echo renders in its thread.
///
/// JSON form `"main"` or `{"thread": root}`.
package enum SendThread: Sendable, Hashable, JSONCodable {
    /// The main timeline.
    case main
    /// The thread of this root.
    case thread(root: EventId)

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch json.kind {
        case .string:
            guard try json.string() == "main" else {
                throw SendText.violation("sync.send.thread")
            }
            self = .main
        default:
            self = .thread(root: try json.decode(EventId.self, at: "thread"))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .main: "main"
        case .thread(let root): ["thread": root.jsonValue()]
        }
    }
}

/// The queue a room event is sent in (DC 12.1, backbone 4.3): the room's lane, or one call's signalling lane,
/// which a parked room message never holds up (ES 1.6.4).
///
/// JSON form `"room"` or `{"call": id}`.
package enum SendLane: Sendable, Hashable, JSONCodable {
    /// The room's serial lane.
    case room
    /// The signalling lane of one call.
    case call(CallID)

    /// The engine's lane for `room`.
    package func lane(in room: RoomId) -> Lane {
        switch self {
        case .room: .serial(.room(room))
        case .call(let call): .serial(.call(room, call))
        }
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch json.kind {
        case .string:
            guard try json.string() == "room" else {
                throw SendText.violation("sync.send.lane")
            }
            self = .room
        default:
            self = .call(try json.decode(CallID.self, at: "call"))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .room: "room"
        case .call(let call): ["call": call.jsonValue()]
        }
    }
}

/// `OutgoingKind` as a payload member: its persisted code.
extension OutgoingKind {
    /// Decodes the code at `key`; an unknown code is a constraint violation.
    static func decode(_ json: JSONView, at key: JSONKey) throws(JSONDecodingError) -> OutgoingKind {
        guard let kind = OutgoingKind(rawValue: try json.decode(Int64.self, at: key)) else {
            throw SendText.violation("sync.send.outgoingKind")
        }
        return kind
    }

    /// The code as JSON.
    var json: JSONValue { .number(JSONNumber(rawValue)) }
}
