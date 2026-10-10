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
/// who chose to look offline is never made online by syncing.
///
/// ```swift
/// let command = try Command(SetPresenceCommand(presence: .unavailable), lane: .independent, origin: .ui)
/// ```
package struct SetPresenceCommand: CommandPayload {
    /// `sync.setPresence`.
    package static let kind = CommandKindID("sync.setPresence")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The chosen presence.
    package let presence: OwnPresence

    /// A command choosing `presence`.
    package init(presence: OwnPresence) {
        self.presence = presence
    }

    /// Decodes `{presence}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        presence = try json.decode(OwnPresence.self, at: "presence")
    }

    /// Encodes `{presence}`.
    package func jsonValue() -> JSONValue {
        ["presence": presence.jsonValue()]
    }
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
