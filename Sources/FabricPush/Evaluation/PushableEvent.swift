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
/// let decrypted = try PushableEvent(decryptedType: type, content: content, envelope: envelope, room: room)
/// ```
package struct PushableEvent: Sendable {
    /// The room of the event, from its container.
    package let room: RoomId
    /// The sender, from the envelope.
    package let sender: UserId
    package let form: PushableForm
    package let type: String?
    /// Readable content only. An encrypted envelope must never supply preview text.
    package let content: JSONView?
    private let envelope: JSONView
    private var bodyOverride: UserText?

    /// An event evaluated as received: an unencrypted timeline or state event, or a stripped state event of
    /// `invite_state` (the user's own invite, `.m.rule.invite_for_me`).
    package init(clear event: JSONView, room: RoomId) throws(PushableEventError) {
        self.room = room
        sender = try Self.sender(of: event)
        envelope = event
        form = .clear
        type = try? event["type"]?.string()
        content = event["content"]
    }

    /// A decrypted event: its clear `type` and `content` from the Megolm payload, every other property from
    /// the `m.room.encrypted` envelope.
    package init(decryptedType: String, content: JSONView, envelope: JSONView, room: RoomId) throws(PushableEventError) {
        self.room = room
        sender = try Self.sender(of: envelope)
        self.envelope = envelope
        form = .decrypted
        type = decryptedType
        self.content = content
    }

    /// An undecryptable event, evaluated as its `m.room.encrypted` envelope so `.m.rule.encrypted` and
    /// `.m.rule.encrypted_room_one_to_one` apply; it is evaluated again once it decrypts (PN 1.7.6).
    package init(undecryptable envelope: JSONView, room: RoomId) throws(PushableEventError) {
        self.room = room
        sender = try Self.sender(of: envelope)
        self.envelope = envelope
        form = .undecryptable
        type = try? envelope["type"]?.string()
        content = nil
    }

    /// The property at `path` of the event as evaluated.
    ///
    /// In a decrypted event `type` and `content` come from the payload, except `content.m.relates_to`, which
    /// always comes from the envelope's cleartext copy: the spec says to ignore a relation inside the payload
    /// (core spec "Forming relationships between events"), so `.m.rule.suppress_edits` sees what the server
    /// sees.
    package func property(at path: DottedPath) -> EventProperty {
        guard !path.isExactly(["room_id"]) else {
            return .string(room.rawValue)
        }
        if let bodyOverride, path.isContentBody { return .string(bodyOverride.revealForDisplay()) }
        if form == .decrypted {
            if path.starts(with: ["type"]) {
                guard path.names.count == 1, let type else { return .absent }
                return .string(type)
            }
            if path.starts(with: ["content"]), !path.starts(with: ["content", "m.relates_to"]) {
                let value = path.names.dropFirst().reduce(content) { $0?[JSONKey($1)] }
                return value.map(EventProperty.value) ?? .absent
            }
        }
        return path.value(in: envelope).map(EventProperty.value) ?? .absent
    }

    /// Replaces just the text matched by content rules. Sender, relation and all other event facts remain authoritative.
    package func overridingBody(with body: UserText) -> Self {
        var event = self
        event.bodyOverride = body
        return event
    }

    package var isState: Bool { envelope["state_key"]?.kind == .string }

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

package enum PushableForm: Sendable, Equatable {
    case clear
    case decrypted
    case undecryptable
}

/// The value a dotted path names in an event.
package enum EventProperty: Sendable {
    /// No such property.
    case absent
    case value(JSONView)
    /// A supplied room identifier, decrypted type or authored body.
    case string(String)
}

/// Why an event cannot be evaluated.
package enum PushableEventError: Error, Sendable, Equatable {
    /// The event, envelope or payload is not a JSON object.
    case notAnObject
    /// The envelope's `sender` is missing or not a user ID.
    case invalidSender(JSONDecodingError)
}
