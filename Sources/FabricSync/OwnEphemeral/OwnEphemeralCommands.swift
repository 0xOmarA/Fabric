package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// Tells the room's other members that the user started or stopped typing (DC 12.1 `sync.typing`, ES 1.8.6 rule
/// 11): the composer submits it on its first committed keystroke, every 20 s while the user keeps typing, and with
/// the stop on send or clear. The import keeps only the newest state per room, so a burst of commands queued while
/// the owner was busy or offline sends one request.
///
/// ```swift
/// let command = try Command(SetTypingCommand(room: room, typing: .typing), lane: .independent, origin: .ui)
/// ```
package struct SetTypingCommand: CommandPayload {
    /// `sync.setTyping`.
    package static let kind = CommandKindID("sync.setTyping")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room the user types in.
    package let room: RoomId
    /// Whether the user is typing.
    package let typing: OwnTyping

    /// A command from its parts.
    package init(room: RoomId, typing: OwnTyping) {
        self.room = room
        self.typing = typing
    }

    /// Decodes `{room, typing}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        typing = try json.decode(OwnTyping.self, at: "typing")
    }

    /// Encodes `{room, typing}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "typing": typing.jsonValue()]
    }
}

/// Sets the presence the user chose for the account (DC 12.1 `sync.presence`, `presence.md`): the import keeps the
/// newest choice, `sync.presence` publishes it, and the app's `/sync` requests carry it as `set_presence`, so a user
/// who chose to look offline is never made online by syncing. The choice can set or clear the status message
/// (`status_msg`, "in a meeting") or leave the one the user last chose. A command without a presence changes only the
/// status message and keeps the presence the outbox holds when the owner imports it, so a status saved while an
/// earlier presence choice is still in the inbox never undoes that choice (DESIGN 3.24.2).
///
/// ```swift
/// let command = try Command(SetPresenceCommand(presence: .unavailable, status: .message(try PresenceStatusText("In a meeting"))), lane: .independent, origin: .ui)
/// let status = try Command(SetPresenceCommand(keepingPresence: .cleared), lane: .independent, origin: .ui)
/// ```
package struct SetPresenceCommand: CommandPayload {
    /// `sync.setPresence`.
    package static let kind = CommandKindID("sync.setPresence")
    /// One encoding so far: the `status` member is optional, so a command written before it decodes as `unchanged`.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The chosen presence; nil keeps the one the outbox holds at import (a command that sets only the status).
    package let presence: OwnPresence?
    /// What the choice does to the status message.
    package let status: PresenceStatusChoice

    /// A command choosing `presence` and doing `status` to the status message.
    package init(presence: OwnPresence, status: PresenceStatusChoice) {
        self.presence = presence
        self.status = status
    }

    /// A command choosing `presence` that leaves the status message as it is.
    package init(presence: OwnPresence) {
        self.init(presence: presence, status: .unchanged)
    }

    /// A command that does `status` to the status message and keeps the presence the outbox holds when it is imported.
    package init(keepingPresence status: PresenceStatusChoice) {
        presence = nil
        self.status = status
    }

    /// Decodes `{presence?, status?}`: no `presence` keeps the stored one; no `status` leaves the message, `""` clears
    /// it, other text sets it.
    package init(json: JSONView) throws(JSONDecodingError) {
        presence = try json.decodeIfPresent(OwnPresence.self, at: "presence")
        status = try PresenceStatusChoice(sent: try json.decodeIfPresent(String.self, at: "status"))
    }

    /// Encodes `{presence?, status?}`.
    package func jsonValue() -> JSONValue {
        switch (presence, status.sent) {
        case (.some(let presence), .some(let text)): ["presence": presence.jsonValue(), "status": .string(text)]
        case (.some(let presence), .none): ["presence": presence.jsonValue()]
        case (.none, .some(let text)): ["status": .string(text)]
        case (.none, .none): [:]
        }
    }
}

/// What a presence choice does to the user's status message (`presence.yaml` `status_msg`).
package enum PresenceStatusChoice: Sendable, Hashable {
    /// Leaves the message as the user last set or cleared it through Fabric: the outbox keeps that message and the
    /// request sends it again, or sends no `status_msg` when the user never set one.
    case unchanged
    /// Clears it: `status_msg` is sent empty.
    case cleared
    /// Sets it.
    case message(PresenceStatusText)

    /// The `status_msg` this choice stores, absent when it leaves the stored one.
    package var sent: String? {
        switch self {
        case .unchanged: nil
        case .cleared: ""
        case .message(let text): text.text
        }
    }

    /// The choice that sends `sent`: absent leaves, empty clears, other text sets (and must be a valid message).
    package init(sent: String?) throws(JSONDecodingError) {
        switch sent {
        case .none: self = .unchanged
        case .some(let text) where text.isEmpty: self = .cleared
        case .some(let text):
            do throws(PresenceStatusTextError) {
                self = .message(try PresenceStatusText(text))
            } catch {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.presenceStatus.invalid")))
            }
        }
    }
}

/// A status message the user can set: not empty (an empty one is `PresenceStatusChoice.cleared`) and at most
/// `maximumCharacters` characters (DC 12.1; the spec sets no limit, this bounds what one request and one row hold).
package struct PresenceStatusText: Sendable, Hashable {
    /// The longest message, in characters.
    package static let maximumCharacters = 256

    /// The message.
    package let text: String

    /// `text` as a status message.
    package init(_ text: String) throws(PresenceStatusTextError) {
        guard !text.isEmpty else {
            throw .empty
        }
        guard text.count <= Self.maximumCharacters else {
            throw .tooLong
        }
        self.text = text
    }
}

/// Why a text is not a status message.
package enum PresenceStatusTextError: Error, Sendable, Equatable {
    /// It is empty; clearing is `PresenceStatusChoice.cleared`.
    case empty
    /// It has more than `PresenceStatusText.maximumCharacters` characters.
    case tooLong
}

/// Typing states encode as a boolean, as the wire's `typing` member does.
extension OwnTyping: JSONCodable {
    /// Decodes `true` (typing) or `false` (stopped).
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try json.decode(Bool.self) ? .typing : .stopped
    }

    /// Encodes `true` or `false`.
    package func jsonValue() -> JSONValue {
        .bool(self == .typing)
    }
}

/// Own presence choices encode as the wire's presence names.
extension OwnPresence: JSONCodable {
    /// Decodes `online`, `unavailable` or `offline`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.string() {
        case "online": self = .online
        case "unavailable": self = .unavailable
        case "offline": self = .offline
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.ownPresence.unknown")))
        }
    }

    /// Encodes the wire name.
    package func jsonValue() -> JSONValue {
        .string(wireName)
    }

    /// The presence name the spec uses (`presence.yaml`, `sync.yaml` `set_presence`).
    var wireName: String {
        switch self {
        case .online: "online"
        case .unavailable: "unavailable"
        case .offline: "offline"
        }
    }
}
