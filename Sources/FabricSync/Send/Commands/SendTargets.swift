package import FabricCore
internal import FabricE2EE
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

/// The queue a room event is sent in (DC 12.1, backbone 4.3): the room's lane, one call's signalling lane, which a
/// parked room message never holds up (ES 1.6.4), or the room's verification lane, which carries the events of
/// this device's verification flows with another user (EI 1.18, 1.24) and is never held up by a message parked on
/// the sharing policy either.
///
/// JSON form `"room"`, `{"call": id}`, or `{"verification": "request" | "event", "peer": user}`.
package enum SendLane: Sendable, Hashable, JSONCodable {
    /// The room's serial lane.
    case room
    /// The signalling lane of one call.
    case call(CallID)
    /// The room's verification lane, for an event of a flow with another user.
    case verification(VerificationSend)

    /// The engine's lane for `room`.
    package func lane(in room: RoomId) -> Lane {
        switch self {
        case .room: .serial(.room(room))
        case .call(let call): .serial(.call(room, call))
        case .verification: .serial(.verification(room))
        }
    }

    /// What EI encrypts the event for (EI 1.17): verification events are shared with both users' devices only and
    /// never wait on the sharing policy.
    var purpose: SendPurpose {
        switch self {
        case .room, .call: .roomEvent
        case .verification(let send): .verification(peer: send.peer)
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
            if json["verification"] != nil {
                self = .verification(try VerificationSend(json: json))
            } else {
                self = .call(try json.decode(CallID.self, at: "call"))
            }
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .room: "room"
        case .call(let call): ["call": call.jsonValue()]
        case .verification(let send): send.jsonValue()
        }
    }
}

/// Which event of a verification flow with another user a send carries (EI 1.24): the request, whose event ID
/// the send hands to EI as the flow's ID once the server answers, or one of the flow's later events.
///
/// JSON form `{"verification": "request" | "event", "peer": user}`.
package enum VerificationSend: Sendable, Hashable, JSONCodable {
    /// This device's `m.key.verification.request` to `user`.
    case request(to: UserId)
    /// Another event of a flow with `peer`.
    case flowEvent(peer: UserId)

    /// The other user of the flow.
    package var peer: UserId {
        switch self {
        case .request(let user): user
        case .flowEvent(let peer): peer
        }
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let peer = try json.decode(UserId.self, at: "peer")
        switch try json.decode(String.self, at: "verification") {
        case "request": self = .request(to: peer)
        case "event": self = .flowEvent(peer: peer)
        default: throw SendText.violation("sync.send.verification")
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .request(let user): ["verification": "request", "peer": user.jsonValue()]
        case .flowEvent(let peer): ["verification": "event", "peer": peer.jsonValue()]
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
