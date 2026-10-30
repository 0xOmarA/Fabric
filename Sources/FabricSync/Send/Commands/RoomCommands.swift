package import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricWork

/// Sets one state key (DC 12.1 `sync.setState`): name, topic, avatar, join rules, history visibility, guest
/// access, enabling encryption. Pinned events, power levels and server ACLs are shared documents (DC 13).
///
/// ```swift
/// let command = try Command(SetStateCommand(room: room, eventType: topic, stateKey: "", content: ["topic": "Plans"]), lane: .serial(.room(room)), origin: .ui)
/// ```
package struct SetStateCommand: CommandPayload {
    /// `sync.setState`.
    package static let kind = CommandKindID("sync.setState")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room.
    package let room: RoomId
    /// The state event type.
    package let eventType: EventType
    /// The state key.
    package let stateKey: StateKey
    /// The content.
    package let content: JSONObject

    /// A command from its parts.
    package init(room: RoomId, eventType: EventType, stateKey: StateKey, content: JSONObject) {
        self.room = room
        self.eventType = eventType
        self.stateKey = stateKey
        self.content = content
    }

    /// Decodes `{"room", "type", "key", "content"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        eventType = try json.decode(EventType.self, at: "type")
        stateKey = StateKey(try json.decode(String.self, at: "key"))
        guard case .object(let object) = try json.member("content").value() else {
            throw SendText.violation("sync.setState.content")
        }
        content = object
    }

    /// Encodes `{"room", "type", "key", "content"}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "type": eventType.jsonValue(), "key": .string(stateKey.rawValue), "content": .object(content)]
    }
}

/// Changes a membership (DC 12.1 `sync.membership`): join, leave, invite, kick, ban, unban, knock, forget, each
/// working offline (queued on the room's lane, DC 9.2).
package struct MembershipCommand: CommandPayload {
    /// `sync.membership`.
    package static let kind = CommandKindID("sync.membership")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room.
    package let room: RoomId
    /// The change.
    package let action: MembershipAction
    /// The reason sent with it.
    package let reason: StatedReason

    /// A command from its parts.
    package init(room: RoomId, action: MembershipAction, reason: StatedReason = .none) {
        self.room = room
        self.action = action
        self.reason = reason
    }

    /// Decodes `{"room", "action", "reason"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        action = try json.decode(MembershipAction.self, at: "action")
        reason = try json.decode(StatedReason.self, at: "reason")
    }

    /// Encodes `{"room", "action", "reason"}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "action": action.jsonValue(), "reason": reason.jsonValue()]
    }
}

/// One membership change.
///
/// JSON form `{"action": "<case>", ...}` with `"user"` or `"via"`.
package enum MembershipAction: Sendable, Hashable, JSONCodable {
    /// Join the room, through these servers.
    case join(via: [ServerName])
    /// Leave the room, or reject an invite.
    case leave
    /// Invite a user.
    case invite(UserId)
    /// Kick a user.
    case kick(UserId)
    /// Ban a user.
    case ban(UserId)
    /// Lift a user's ban.
    case unban(UserId)
    /// Knock on the room, through these servers.
    case knock(via: [ServerName])
    /// Forget a room the user left.
    case forget

    /// Whether the action changes the user's own membership (join, leave or reject, knock, forget), not another
    /// member's.
    package var changesOwnMembership: Bool {
        switch self {
        case .join, .leave, .knock, .forget: true
        case .invite, .kick, .ban, .unban: false
        }
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "action") {
        case "join": self = .join(via: try json.decode([ServerName].self, at: "via"))
        case "leave": self = .leave
        case "invite": self = .invite(try json.decode(UserId.self, at: "user"))
        case "kick": self = .kick(try json.decode(UserId.self, at: "user"))
        case "ban": self = .ban(try json.decode(UserId.self, at: "user"))
        case "unban": self = .unban(try json.decode(UserId.self, at: "user"))
        case "knock": self = .knock(via: try json.decode([ServerName].self, at: "via"))
        case "forget": self = .forget
        default: throw SendText.violation("sync.membership.action")
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .join(let via): ["action": "join", "via": .array(via.map { $0.jsonValue() })]
        case .leave: ["action": "leave"]
        case .invite(let user): ["action": "invite", "user": user.jsonValue()]
        case .kick(let user): ["action": "kick", "user": user.jsonValue()]
        case .ban(let user): ["action": "ban", "user": user.jsonValue()]
        case .unban(let user): ["action": "unban", "user": user.jsonValue()]
        case .knock(let via): ["action": "knock", "via": .array(via.map { $0.jsonValue() })]
        case .forget: ["action": "forget"]
        }
    }
}

/// Creates a room (DC 12.1 `sync.createRoom`): the request as the user composed it; the import adds the
/// idempotency key to `creation_content` (backbone 4.5, D11).
package struct CreateRoomCommand: CommandPayload {
    /// `sync.createRoom`.
    package static let kind = CommandKindID("sync.createRoom")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The request; its `invite_3pid` is never sent as given (it would carry an identity token), only `thirdParty` is.
    package let request: CreateRoomRequest
    /// The people invited by email address or phone number, whose `invite_3pid` objects get the identity session's
    /// credentials when the request is made (EI 1.37).
    package let thirdParty: [ThirdPartyInvitee]

    /// A command for `request`, inviting `thirdParty` by their addresses.
    package init(request: CreateRoomRequest, thirdParty: [ThirdPartyInvitee] = []) {
        self.request = request
        self.thirdParty = thirdParty
    }

    /// Decodes `{"request", "thirdParty"?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        request = try json.decode(CreateRoomRequest.self, at: "request")
        thirdParty = try json.decodeOptional([ThirdPartyInvitee].self, at: "thirdParty") ?? []
    }

    /// Encodes `{"request", "thirdParty"?}`.
    package func jsonValue() -> JSONValue {
        guard !thirdParty.isEmpty else {
            return ["request": request.jsonValue()]
        }
        return ["request": request.jsonValue(), "thirdParty": .array(thirdParty.map { $0.jsonValue() })]
    }
}

/// Opens a direct chat with a user that has none yet (DC 9.5 `sync.openDM`): an encrypted trusted private chat
/// with the user invited, then `m.direct` lists it.
package struct OpenDMCommand: CommandPayload {
    /// `sync.openDM`.
    package static let kind = CommandKindID("sync.openDM")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The other user.
    package let user: UserId

    /// A command for `user`.
    package init(user: UserId) {
        self.user = user
    }

    /// Decodes `{"user"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        user = try json.decode(UserId.self, at: "user")
    }

    /// Encodes `{"user"}`.
    package func jsonValue() -> JSONValue {
        ["user": user.jsonValue()]
    }
}
