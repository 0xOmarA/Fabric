package import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricStore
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
/// working offline (queued on the room's lane, DC 9.2). Version 2 (agent access 15.8) lets a join carry a first
/// message: accepting a person's invitation in order to message them, which the join queues as a dependent send once
/// the server accepted it (`FirstMessageSends`), so the message is sent once and never when the join fails. It also
/// marks a join or leave that answers an invitation the user holds (an agent's accept or decline), so a refusal that
/// says the invitation no longer holds is told from any other refusal by the command alone, for good.
package struct MembershipCommand: CommandPayload {
    /// `sync.membership`.
    package static let kind = CommandKindID("sync.membership")
    /// Version 2 adds a join's first message; version 1 payloads read unchanged, and a build that knows only version 1
    /// never joins without sending the message the join carries (backbone 4.2).
    package static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 2)

    /// The room.
    package let room: RoomId
    /// The change.
    package let action: MembershipAction
    /// The reason sent with it.
    package let reason: StatedReason
    /// The message sent into the room once a join was accepted; only a join carries one.
    package let firstMessage: FirstMessage?
    /// Whether the change answers an invitation the user held when it was made: an accept (a join) or a decline (a
    /// leave); no other change answers one.
    package let answersInvitation: Bool

    /// A command from its parts; a first message is kept only for a join, and only a join or a leave answers an
    /// invitation.
    package init(
        room: RoomId, action: MembershipAction, reason: StatedReason = .none, firstMessage: FirstMessage? = nil, answersInvitation: Bool = false
    ) {
        self.room = room
        self.action = action
        self.reason = reason
        if case .join = action {
            self.firstMessage = firstMessage
        } else {
            self.firstMessage = nil
        }
        self.answersInvitation = answersInvitation && Self.mayAnswer(action)
    }

    /// Decodes `{"room", "action", "reason", "message"?, "answers_invite"?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        action = try json.decode(MembershipAction.self, at: "action")
        reason = try json.decode(StatedReason.self, at: "reason")
        let message = try json["message"].map { member throws(JSONDecodingError) in try FirstMessage(json: member) }
        if case .join = action {
            firstMessage = message
        } else {
            guard message == nil else {
                throw SendText.violation("sync.membership.message")
            }
            firstMessage = nil
        }
        let answers = try json["answers_invite"].map { member throws(JSONDecodingError) in try member.decode(Bool.self) } ?? false
        guard !answers || Self.mayAnswer(action) else {
            throw SendText.violation("sync.membership.answersInvite")
        }
        answersInvitation = answers
    }

    /// Encodes `{"room", "action", "reason", "message"?, "answers_invite"?}`; a change with no message that answers no
    /// invitation encodes as version 1 did.
    package func jsonValue() -> JSONValue {
        var object: JSONObject = ["room": room.jsonValue(), "action": action.jsonValue(), "reason": reason.jsonValue()]
        if let firstMessage {
            object["message"] = firstMessage.jsonValue()
        }
        if answersInvitation {
            object["answers_invite"] = true
        }
        return .object(object)
    }

    /// Whether `action` can answer an invitation: a join accepts one, a leave declines one.
    private static func mayAnswer(_ action: MembershipAction) -> Bool {
        switch action {
        case .join, .leave: true
        case .invite, .kick, .ban, .unban, .knock, .forget: false
        }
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

/// Creates a room (DC 12.1 `sync.createRoom`): the request as the user composed it and where the room goes; the import
/// adds the idempotency key to `creation_content` (backbone 4.5, D11).
///
/// A room created inside a space carries the space in the command, so the creation intent itself queues the space's
/// `m.space.child` once the room exists (its `settle` step, CR-W12-98): the placement is as durable as the creation and
/// never depends on the form that asked for it still waiting.
package struct CreateRoomCommand: CommandPayload {
    /// `sync.createRoom`.
    package static let kind = CommandKindID("sync.createRoom")
    /// Version 2 adds `space`; version 1 commands read as standalone rooms, and a build that knows only version 1 leaves
    /// a version 2 command in the inbox rather than create the room without its place (backbone 4.2). Version 3 adds the
    /// room's first message (New Message to several people), which a build that knows only version 2 never drops.
    package static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 3)

    /// The request; its `invite_3pid` is never sent as given (it would carry an identity token), only `thirdParty` is.
    package let request: CreateRoomRequest
    /// The people invited by email address or phone number, whose `invite_3pid` objects get the identity session's
    /// credentials when the request is made (EI 1.37).
    package let thirdParty: [ThirdPartyInvitee]
    /// Where the room goes once it exists.
    package let place: CreationPlace
    /// The message sent once the room exists, if any: queued in the transaction that records the room, so it is sent
    /// even when the process stops in between, and never when the room is never made.
    package let firstMessage: FirstMessage?

    /// A command for `request`, inviting `thirdParty` by their addresses, placed at `place`, sending `firstMessage` once
    /// the room exists when given.
    package init(request: CreateRoomRequest, thirdParty: [ThirdPartyInvitee] = [], place: CreationPlace = .standalone, firstMessage: FirstMessage? = nil) {
        self.request = request
        self.thirdParty = thirdParty
        self.place = place
        self.firstMessage = firstMessage
    }

    /// Decodes `{"request", "thirdParty"?, "space"?, "message"?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        request = try json.decode(CreateRoomRequest.self, at: "request")
        thirdParty = try json.decodeOptional([ThirdPartyInvitee].self, at: "thirdParty") ?? []
        place = try json.decodeOptional(RoomId.self, at: "space").map(CreationPlace.inSpace) ?? .standalone
        firstMessage = try json["message"].map { message throws(JSONDecodingError) in try FirstMessage(json: message) }
    }

    /// Encodes `{"request", "thirdParty"?, "space"?, "message"?}`.
    package func jsonValue() -> JSONValue {
        var members: [JSONObject.Member] = [JSONObject.Member(key: "request", value: request.jsonValue())]
        if !thirdParty.isEmpty {
            members.append(JSONObject.Member(key: "thirdParty", value: .array(thirdParty.map { $0.jsonValue() })))
        }
        if case .inSpace(let space) = place {
            members.append(JSONObject.Member(key: "space", value: space.jsonValue()))
        }
        if let firstMessage {
            members.append(JSONObject.Member(key: "message", value: firstMessage.jsonValue()))
        }
        return .object(JSONObject(members: members))
    }
}

/// Where a new room is placed.
package enum CreationPlace: Sendable, Hashable {
    /// On its own.
    case standalone
    /// Inside this space: the room names the space as its canonical parent in its initial state, and once it exists
    /// the space lists it as a child.
    case inSpace(RoomId)
}

/// Opens a direct chat with a user that has none yet (DC 9.5 `sync.openDM`): an encrypted trusted private chat
/// with the user invited, then `m.direct` lists it. Version 2 (agent access 15.8) may carry the chat's first message,
/// which the creation queues as a dependent send in the transaction that records the room, so the message is sent once
/// the room exists even when the process stops in between, and never when the room is never made.
package struct OpenDMCommand: CommandPayload {
    /// `sync.openDM`.
    package static let kind = CommandKindID("sync.openDM")
    /// Version 2 adds the first message, version 3 the person's check (`checks_person`); older payloads read unchanged,
    /// and a build that knows only an older version never creates the chat without its message or its check (backbone
    /// 4.2).
    package static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 3)

    /// The other user.
    package let user: UserId
    /// The message sent once the chat exists, if any.
    package let firstMessage: FirstMessage?
    /// Whether the creation first reads the person's profile and ends `M_NOT_FOUND` when the server says they do not
    /// exist: an agent's `message_person`, whose check runs after the person's Allow, never before it.
    package let checksPerson: Bool

    /// A command for `user`, sending `firstMessage` into the new chat when given, checking the person first when asked.
    package init(user: UserId, firstMessage: FirstMessage? = nil, checksPerson: Bool = false) {
        self.user = user
        self.firstMessage = firstMessage
        self.checksPerson = checksPerson
    }

    /// Decodes `{"user", "message"?, "checks_person"?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        user = try json.decode(UserId.self, at: "user")
        firstMessage = try json["message"].map { message throws(JSONDecodingError) in try FirstMessage(json: message) }
        checksPerson = try json.decodeOptional(Bool.self, at: "checks_person") ?? false
    }

    /// Encodes `{"user", "message"?, "checks_person"?}`.
    package func jsonValue() -> JSONValue {
        var object: JSONObject = ["user": user.jsonValue()]
        if let firstMessage {
            object["message"] = firstMessage.jsonValue()
        }
        if checksPerson {
            object["checks_person"] = true
        }
        return .object(object)
    }
}

/// The first message of a direct chat Fabric creates (`OpenDMCommand` version 2): an `m.room.message` content built
/// before the room exists (`ComposerContent.messageContent`), the transaction its send keeps for life and the ID of
/// that send, both chosen when the command is made, so its outgoing row, its event and its send's intent are found by
/// them after any restart. The send's intent takes that ID, and for an agent's command the store keeps how it ended
/// under it (`AgentCommands`), so the operation reads the message's own end: sent, not sent, or still on its way. A
/// message confined to unencrypted rooms (`SendConfinement`, an accepted invitation's under a grant that leaves encrypted
/// conversations out) is withheld once the room is known encrypted.
package struct FirstMessage: Sendable, Hashable, JSONCodable {
    /// The send's transaction.
    package let transaction: TransactionId
    /// The send's ID: its intent's identity.
    package let send: CommandID
    /// The `m.room.message` content, without a relation.
    package let content: JSONObject
    /// The rooms its send may go into.
    package let confinement: SendConfinement

    /// A first message of `content` with a fresh transaction and send ID.
    package init(content: JSONObject, confinement: SendConfinement = .anyRoom) {
        self.init(transaction: .generate(), send: .random(), content: content, confinement: confinement)
    }

    /// A first message from its parts.
    package init(transaction: TransactionId, send: CommandID, content: JSONObject, confinement: SendConfinement = .anyRoom) {
        self.transaction = transaction
        self.send = send
        self.content = content
        self.confinement = confinement
    }

    /// Decodes `{"txn", "send", "content", "only"?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        transaction = try json.decode(TransactionId.self, at: "txn")
        send = try CommandID(hex: try json.member("send").decode(String.self), rule: "sync.openDM.message.send")
        guard case .object(let object) = try json.member("content").value() else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.openDM.message.content")))
        }
        content = object
        confinement = try json["only"].map { member throws(JSONDecodingError) in try SendConfinement(json: member) } ?? .anyRoom
    }

    /// Encodes `{"txn", "send", "content"}`, with `"only"` for a confined message alone.
    package func jsonValue() -> JSONValue {
        guard case .unencryptedRooms = confinement else {
            return ["txn": transaction.jsonValue(), "send": send.hexValue, "content": .object(content)]
        }
        return ["txn": transaction.jsonValue(), "send": send.hexValue, "content": .object(content), "only": confinement.jsonValue()]
    }
}
