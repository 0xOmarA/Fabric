import FabricCore
import FabricJSON

/// Rooms: creation, membership, sends and state, with the rules tuwunel applies and FakeServerModelInteropTests checks
/// against it.
///
/// - `POST /createRoom` writes, in tuwunel's order, `m.room.create` (room version 12), the creator's join,
///   `m.room.power_levels`, `m.room.join_rules` (`invite` unless the preset is `public_chat`),
///   `m.room.history_visibility` `shared`, `m.room.guest_access` `can_join` (not for `public_chat`), then
///   `initial_state`, the name, the topic and the invites.
/// - A join needs an invite or the `public` join rule, and a guest needs `can_join` guest access even when invited;
///   joining again changes nothing; joining a room the server does not hold is 500 `M_UNKNOWN`, tuwunel's answer when
///   it has no server to join through. A leave needs a join or an invite (rejecting it). Only a joined user sends, invites or writes state, and only a user who is not joined or banned is
///   invited. Only a joined user reads state; anyone else, invited or not, gets 404 `M_NOT_FOUND`, as from tuwunel.
/// - `PUT /send/{type}/{txnId}` is idempotent per device: the same transaction ID from the same device answers the
///   event it made; another device of the same user makes a new event.
extension ModelState {
    /// `POST /createRoom`.
    mutating func createRoom(_ request: ModelRequest, by device: DeviceRef, now: ServerInstant) throws(ModelRefusal)
        -> ServerResponse
    {
        let body = try request.requireJSON()
        let preset = body.field("preset")?.textValue ?? "private_chat"
        guard ["private_chat", "public_chat", "trusted_private_chat"].contains(preset) else {
            throw .unsupported("unknown preset \(preset)")
        }
        let creator = device.user
        let room = newRoomId()
        rooms[room] = RoomRecord(id: room)
        roomOrder.append(room)
        var creation = body.field("creation_content") ?? .members([])
        creation = creation.setting("room_version", to: "12")
        append(to: room, sender: creator, type: "m.room.create", stateKey: "", content: creation, now: now)
        append(
            to: room, sender: creator, type: "m.room.member", stateKey: creator,
            content: memberContent("join", of: creator), now: now)
        append(
            to: room, sender: creator, type: "m.room.power_levels", stateKey: "", content: Self.powerLevels, now: now)
        let joinRule = preset == "public_chat" ? "public" : "invite"
        append(
            to: room, sender: creator, type: "m.room.join_rules", stateKey: "",
            content: .members([ModelMember("join_rule", .string(joinRule))]), now: now)
        append(
            to: room, sender: creator, type: "m.room.history_visibility", stateKey: "",
            content: .members([ModelMember("history_visibility", "shared")]), now: now)
        if preset != "public_chat" {
            append(
                to: room, sender: creator, type: "m.room.guest_access", stateKey: "",
                content: .members([ModelMember("guest_access", "can_join")]), now: now)
        }
        for entry in body.field("initial_state")?.arrayElements ?? [] {
            guard let type = entry.field("type")?.textValue, let content = entry.field("content") else {
                throw .badJSON("an initial_state entry lacks type or content")
            }
            append(
                to: room, sender: creator, type: type, stateKey: entry.field("state_key")?.textValue ?? "",
                content: content, now: now)
        }
        if let name = body.field("name")?.textValue {
            append(
                to: room, sender: creator, type: "m.room.name", stateKey: "",
                content: .members([ModelMember("name", .string(name))]), now: now)
        }
        if let topic = body.field("topic")?.textValue {
            append(
                to: room, sender: creator, type: "m.room.topic", stateKey: "",
                content: .members([ModelMember("topic", .string(topic))]), now: now)
        }
        for invitee in body.field("invite")?.arrayElements?.compactMap(\.textValue) ?? [] {
            append(
                to: room, sender: creator, type: "m.room.member", stateKey: invitee,
                content: memberContent("invite", of: invitee), now: now)
        }
        return .ok(.members([ModelMember("room_id", .string(room))]))
    }

    /// `POST /rooms/{roomId}/join` and `POST /join/{roomIdOrAlias}`.
    mutating func join(_ room: String, by device: DeviceRef, now: ServerInstant) throws(ModelRefusal) -> ServerResponse
    {
        guard let record = rooms[room] else {
            throw .noServerToJoinThrough
        }
        let user = device.user
        let answer = ServerResponse.ok(.members([ModelMember("room_id", .string(room))]))
        let membership = record.membership(of: user)
        if membership == "join" {
            return answer
        }
        if users[user]?.kind == .guest, record.content("m.room.guest_access")?.field("guest_access")?.textValue != "can_join"
        {
            throw .forbidden("M_FORBIDDEN: Guests are not allowed to join this room")
        }
        let joinRule = record.content("m.room.join_rules")?.field("join_rule")?.textValue
        guard membership == "invite" || joinRule == "public" else {
            throw .forbidden("Auth check failed: cannot join a room that is not `public`")
        }
        append(to: room, sender: user, type: "m.room.member", stateKey: user, content: memberContent("join", of: user), now: now)
        return answer
    }

    /// `POST /rooms/{roomId}/leave`.
    mutating func leave(_ room: String, by device: DeviceRef, now: ServerInstant) throws(ModelRefusal) -> ServerResponse
    {
        let user = device.user
        guard let record = rooms[room], ["join", "invite"].contains(record.membership(of: user)) else {
            throw .forbidden("M_FORBIDDEN: You are not a member of this room.")
        }
        append(to: room, sender: user, type: "m.room.member", stateKey: user, content: memberContent("leave", of: user), now: now)
        return .ok(.members([]))
    }

    /// `POST /rooms/{roomId}/invite`.
    mutating func invite(_ room: String, _ request: ModelRequest, by device: DeviceRef, now: ServerInstant)
        throws(ModelRefusal) -> ServerResponse
    {
        guard let invitee = try request.requireJSON().field("user_id")?.textValue else {
            throw .badJSON("user_id is missing")
        }
        guard let record = rooms[room], record.membership(of: device.user) == "join" else {
            throw .forbidden("Auth check failed: sender's membership is not `join`")
        }
        guard !["join", "ban"].contains(record.membership(of: invitee)) else {
            throw .forbidden("Auth check failed: cannot invite user that is joined or banned")
        }
        append(
            to: room, sender: device.user, type: "m.room.member", stateKey: invitee,
            content: memberContent("invite", of: invitee), now: now)
        return .ok(.members([]))
    }

    /// `PUT /rooms/{roomId}/send/{eventType}/{txnId}`.
    mutating func send(
        _ room: String, type: String, transactionId: String, _ request: ModelRequest, by device: DeviceRef,
        now: ServerInstant
    ) throws(ModelRefusal) -> ServerResponse {
        let transaction = EventTransaction(device: device, id: transactionId)
        if let sent = sentTransactions[transaction] {
            return .ok(.members([ModelMember("event_id", .string(sent))]))
        }
        let content = try request.requireJSON()
        guard let record = rooms[room], record.membership(of: device.user) == "join" else {
            throw .forbidden("Auth check failed: sender's membership is not `join`")
        }
        let eventId = append(
            to: record.id, sender: device.user, type: type, stateKey: nil, content: content, now: now,
            transaction: transaction)
        return .ok(.members([ModelMember("event_id", .string(eventId))]))
    }

    /// `PUT /rooms/{roomId}/state/{eventType}/{stateKey}`.
    mutating func putState(
        _ room: String, type: String, stateKey: String, _ request: ModelRequest, by device: DeviceRef, now: ServerInstant
    ) throws(ModelRefusal) -> ServerResponse {
        let content = try request.requireJSON()
        guard let record = rooms[room], record.membership(of: device.user) == "join" else {
            throw .forbidden("Auth check failed: sender's membership is not `join`")
        }
        let eventId = append(to: record.id, sender: device.user, type: type, stateKey: stateKey, content: content, now: now)
        return .ok(.members([ModelMember("event_id", .string(eventId))]))
    }

    /// `GET /rooms/{roomId}/state/{eventType}/{stateKey}`, and `GET /rooms/{roomId}/state` when `type` is absent.
    func getState(_ room: String, type: String?, stateKey: String, by device: DeviceRef) throws(ModelRefusal)
        -> ServerResponse
    {
        guard let record = rooms[room], record.membership(of: device.user) == "join" else {
            throw .notFound("M_NOT_FOUND: You don't have permission to view this room.")
        }
        guard let type else {
            return .ok(.array(record.events(of: record.state).map { $0.clientEvent(for: device.user) }))
        }
        guard let content = record.content(type, stateKey) else {
            throw .notFound("M_NOT_FOUND: State event not found.")
        }
        return .ok(content)
    }

    /// The power levels of a new room: room version 12 lists no creator, whose power is above every level.
    private static let powerLevels: JSONValue = .members([
        ModelMember("ban", 50),
        ModelMember(
            "events",
            .members([
                ModelMember("m.room.encryption", 100), ModelMember("m.room.history_visibility", 100),
                ModelMember("m.room.power_levels", 100), ModelMember("m.room.server_acl", 100),
                ModelMember("m.room.tombstone", 150),
            ])),
        ModelMember("events_default", 0), ModelMember("invite", 0), ModelMember("kick", 50), ModelMember("redact", 50),
        ModelMember("state_default", 50), ModelMember("users", .members([])), ModelMember("users_default", 0),
    ])
}
