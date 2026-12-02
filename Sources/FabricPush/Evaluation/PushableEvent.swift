package import FabricCore
package import FabricJSON

/// An event as the push evaluator sees it: the JSON its conditions read, the room it belongs to and its
/// sender (PN 1.6.2 "Encrypted", "Invites").
///
/// The room always comes from the container, because sync timelines omit `room_id` and a decrypted payload's
/// own `room_id` is not authoritative (EI guarantees it matches): a condition on `room_id` reads `room`.
/// Every other property is read in place from the event's `JSONView`.
///
/// ```swift
/// let event = try PushableEvent(clear: view, room: room)
/// let decrypted = try PushableEvent(decrypted: payload, envelope: envelope, room: room)
/// ```
package struct PushableEvent: Sendable {
    /// The room of the event, from its container.
    package let room: RoomId
    /// The sender, from the envelope.
    package let sender: UserId
    /// Which JSON the conditions read.
    package let form: PushableForm
    /// A surface may evaluate the authored words without applying its rule to quoted fallback text.
    private var bodyOverride: JSONView?

    /// An event evaluated as received: an unencrypted timeline or state event, or a stripped state event of
    /// `invite_state` (the user's own invite, `.m.rule.invite_for_me`).
    package init(clear event: JSONView, room: RoomId) throws(PushableEventError) {
        self.room = room
        sender = try Self.sender(of: event)
        form = .clear(event)
    }

    /// A decrypted event: its clear `type` and `content` from the Megolm payload, every other property from
    /// the `m.room.encrypted` envelope.
    package init(decrypted payload: JSONView, envelope: JSONView, room: RoomId) throws(PushableEventError) {
        guard payload.kind == .object else {
            throw .notAnObject
        }
        self.room = room
        sender = try Self.sender(of: envelope)
        form = .decrypted(payload: payload, envelope: envelope)
    }

    /// An undecryptable event, evaluated as its `m.room.encrypted` envelope so `.m.rule.encrypted` and
    /// `.m.rule.encrypted_room_one_to_one` apply; it is evaluated again once it decrypts (PN 1.7.6).
    package init(undecryptable envelope: JSONView, room: RoomId) throws(PushableEventError) {
        self.room = room
        sender = try Self.sender(of: envelope)
        form = .undecryptable(envelope: envelope)
    }

    /// The property at `path` of the event as evaluated.
    ///
    /// In a decrypted event `type` and `content` come from the payload, except `content.m.relates_to`, which
    /// always comes from the envelope's cleartext copy: the spec says to ignore a relation inside the payload
    /// (core spec "Forming relationships between events"), so `.m.rule.suppress_edits` sees what the server
    /// sees.
    package func property(at path: DottedPath) -> EventProperty {
        guard !path.isExactly(["room_id"]) else {
            return .identifier(room.rawValue)
        }
        if let bodyOverride, path.isExactly(["content", "body"]) { return .value(bodyOverride) }
        return path.value(in: root(for: path)).map(EventProperty.value) ?? .absent
    }

    /// Replaces just the text matched by content rules. Sender, relation and all other event facts remain authoritative.
    package func overridingBody(with body: JSONView) -> Self {
        var event = self
        event.bodyOverride = body
        return event
    }

    /// The event type as evaluated (`m.room.encrypted` for an undecryptable event).
    package var type: String? {
        switch property(at: DottedPath("type")) {
        case .value(let view): try? view.string()
        case .identifier, .absent: nil
        }
    }

    /// Whether the event as evaluated is a state event (it has a `state_key`).
    package var isState: Bool {
        switch property(at: DottedPath("state_key")) {
        case .value(let view): view.kind == .string
        case .identifier, .absent: false
        }
    }

    /// The JSON a path is looked up in.
    private func root(for path: DottedPath) -> JSONView {
        switch form {
        case .clear(let event):
            return event
        case .undecryptable(let envelope):
            return envelope
        case .decrypted(let payload, let envelope):
            let fromPayload = path.starts(with: ["type"]) || (path.starts(with: ["content"]) && !path.starts(with: ["content", "m.relates_to"]))
            return fromPayload ? payload : envelope
        }
    }

    /// The `sender` of an event object.
    private static func sender(of event: JSONView) throws(PushableEventError) -> UserId {
        guard event.kind == .object else {
            throw .notAnObject
        }
        do {
            return try event.decode(UserId.self, at: "sender")
        } catch {
            throw .invalidSender(error)
        }
    }
}

/// Which JSON a pushable event's conditions read.
package enum PushableForm: Sendable {
    /// The event as received.
    case clear(JSONView)
    /// A decrypted event: the Megolm payload over the envelope.
    case decrypted(payload: JSONView, envelope: JSONView)
    /// An undecryptable event's `m.room.encrypted` envelope.
    case undecryptable(envelope: JSONView)
}

/// The value a dotted path names in an event.
package enum EventProperty: Sendable {
    /// No such property.
    case absent
    /// A value read from the event.
    case value(JSONView)
    /// An identifier the evaluator supplies from the container (`room_id`).
    case identifier(String)
}

/// Why an event cannot be evaluated.
package enum PushableEventError: Error, Sendable, Equatable {
    /// The event, envelope or payload is not a JSON object.
    case notAnObject
    /// The envelope's `sender` is missing or not a user ID.
    case invalidSender(JSONDecodingError)
}
