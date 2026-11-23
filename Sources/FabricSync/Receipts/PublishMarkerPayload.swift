package import FabricCore
package import FabricJSON
package import FabricWork

/// The persisted state of one `sync.publishMarker` intent (DC 11.5): which marker of which room it publishes
/// and, once `prepare` ran, the exact request it froze.
///
/// JSON form `{"room": id, "target": <MarkerTarget>, "frozen"?: <FrozenMarker>}`.
package struct PublishMarkerPayload: IntentPayload {
    /// The room.
    package let room: RoomId
    /// The marker.
    package let target: MarkerTarget
    /// The frozen request, after `prepare`.
    package let request: MarkerRequest

    /// A payload from its parts.
    package init(room: RoomId, target: MarkerTarget, request: MarkerRequest) {
        self.room = room
        self.target = target
        self.request = request
    }

    /// The payload with `frozen` as its request.
    func freezing(_ frozen: FrozenMarker) -> PublishMarkerPayload {
        PublishMarkerPayload(room: room, target: target, request: .frozen(frozen))
    }

    /// The payload with its request thawed, for another `prepare`.
    func thawed() -> PublishMarkerPayload {
        PublishMarkerPayload(room: room, target: target, request: .notFrozen)
    }

    /// The idempotency key: one live intent per (room, marker) (DC 11.5).
    var key: IdempotencyKey {
        IdempotencyKey(kind: PublishMarkerKind.id, naturalText: "\(room.rawValue)|\(target.keyText)")
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        target = try json.decode(MarkerTarget.self, at: "target")
        request = try json.decodeIfPresent(FrozenMarker.self, at: "frozen").map(MarkerRequest.frozen) ?? .notFrozen
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch request {
        case .notFrozen: ["room": room.jsonValue(), "target": target.jsonValue()]
        case .frozen(let frozen): ["room": room.jsonValue(), "target": target.jsonValue(), "frozen": frozen.jsonValue()]
        }
    }
}

/// Which marker an intent publishes.
package enum MarkerTarget: Sendable, Hashable, JSONCodable {
    /// A read receipt of a kind in a timeline.
    case receipt(OwnReceiptKind, MarkerThread)
    /// The `m.fully_read` marker.
    case fullyRead
    /// The `m.marked_unread` flag.
    case markedUnread

    /// The text of the idempotency key.
    var keyText: String {
        switch self {
        case .receipt(let kind, let thread):
            switch thread {
            case .unthreaded: "receipt|\(kind.wireType)|unthreaded"
            case .main: "receipt|\(kind.wireType)|main"
            case .thread(let root): "receipt|\(kind.wireType)|thread|\(root.rawValue)"
            }
        case .fullyRead: "fullyRead"
        case .markedUnread: "markedUnread"
        }
    }

    /// Decodes `{"receipt": kind, "thread": thread}`, `"fullyRead"` or `"markedUnread"`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch json.kind {
        case .string:
            switch try json.string() {
            case "fullyRead": self = .fullyRead
            case "markedUnread": self = .markedUnread
            default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.markerTarget.unknown")))
            }
        default:
            self = .receipt(try json.decode(OwnReceiptKind.self, at: "receipt"), try json.decode(MarkerThread.self, at: "thread"))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .receipt(let kind, let thread): ["receipt": kind.jsonValue(), "thread": thread.jsonValue()]
        case .fullyRead: "fullyRead"
        case .markedUnread: "markedUnread"
        }
    }
}

/// Whether an intent has frozen its request.
package enum MarkerRequest: Sendable, Hashable {
    /// Not yet: `prepare` reads the newest desired value.
    case notFrozen
    /// The request `send` issues.
    case frozen(FrozenMarker)
}

/// The exact value a request publishes.
package enum FrozenMarker: Sendable, Hashable, JSONCodable {
    /// A receipt or the fully-read marker at this event.
    case event(EventId)
    /// The marked-unread flag.
    case flag(MarkedUnreadValue)
    /// The marked-unread flag set from this message (Mark Unread from Here).
    case unreadFrom(EventId)

    /// Decodes `{"event": id}`, `{"unread": bool}` or `{"unread": true, "from": id}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        if let event = try json.decodeIfPresent(EventId.self, at: "event") {
            self = .event(event)
        } else if let from = try json.decodeIfPresent(EventId.self, at: "from") {
            self = .unreadFrom(from)
        } else {
            self = .flag(try json.decode(Bool.self, at: "unread") ? .unread : .read)
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .event(let event): ["event": event.jsonValue()]
        case .flag(let value): ["unread": .bool(value == .unread)]
        case .unreadFrom(let from): ["unread": .bool(true), "from": from.jsonValue()]
        }
    }
}

/// The value of the `m.marked_unread` flag a request sends.
package enum MarkedUnreadValue: Sendable, Hashable {
    /// `unread: true`.
    case unread
    /// `unread: false`.
    case read
}

/// The steps of `sync.publishMarker` (DC 11.5).
package enum PublishMarkerStep: String, IntentStep {
    /// Freeze the request for the current desired value (local).
    case prepare
    /// Send it (remote, value-idempotent).
    case send
}

/// What the server answered: the marker is published.
package struct PublishedMarker: Sendable, Equatable {
    /// An acknowledgement.
    package init() {}
}
