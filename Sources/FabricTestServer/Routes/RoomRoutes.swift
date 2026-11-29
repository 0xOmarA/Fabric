import FabricCore
import FabricJSON

/// Rooms: creation, membership, sends and state, with the rules tuwunel applies and FakeServerModelInteropTests checks
/// against it.
///
/// - `POST /createRoom` writes, in tuwunel's order, `m.room.create` (the request's `room_version`, 12 when it names
///   none; a version tuwunel does not serve is 400 `M_UNSUPPORTED_ROOM_VERSION`), the creator's join,
///   `m.room.power_levels`, `m.room.join_rules` (`invite` unless the preset is `public_chat`),
///   `m.room.history_visibility` `shared`, `m.room.guest_access` `can_join` (not for `public_chat`), then
///   `initial_state`, the name, the topic (in `topic` and, as tuwunel writes it, as the one plain-text block of
///   `m.topic`) and the invites, each carrying `is_direct: true` when the request's `is_direct` is true (CS API
///   `POST /createRoom`), which is how an invited client learns the room is a direct chat. The version decides the rest
///   as tuwunel decides it (`ModelRoomVersion`): before version 12 the room ID names the server and the power levels
///   list the creator at 100 with `m.room.tombstone` at 100; up to version 10 the create event names the creator in
///   `creator`; from 12 on the creator stands above every level, listed nowhere, and `m.room.tombstone` needs 150.
/// - A join needs an invite or the `public` join rule, and a guest needs `can_join` guest access even when invited;
///   joining again changes nothing; joining a room the server does not hold is 500 `M_UNKNOWN`, tuwunel's answer when
///   it has no server to join through.
/// - A leave is answered 200 whatever the caller's membership, as tuwunel answers it. Only a leave from a join, an
///   invite (rejecting it) or a knock (withdrawing it) writes a leave event; any other (no membership, a room the
///   server does not hold, a room already left, a ban) writes none but marks the room left at a new stream position
///   (`LocalLeave`, tuwunel's `clear_local_leave`), so the next incremental `/sync` lists the room under `rooms.leave`
///   once.
/// - Only a joined user sends, invites or writes state, and only a user who is not joined or banned is invited. A send
///   or a state write for a room the server does not hold is 500 `M_UNKNOWN` (tuwunel cannot build the event); an
///   invite into it is 403 `M_FORBIDDEN` like any invite by a user who is not joined.
/// - A joined user reads state, and anyone else whom the room's history visibility lets see it
///   (`RoomRecord.maySeeState(_:)`: in a `shared` room, the default, a former member); anyone else, invited or not,
///   also for a room the server does not hold, gets 404 `M_NOT_FOUND` for a piece of state and 403 `M_FORBIDDEN` for
///   the whole state, as from tuwunel.
/// - `PUT /send/{type}/{txnId}` is idempotent per device: the same transaction ID from the same device answers the
///   event it made; another device of the same user makes a new event. An `m.room.redaction` sent so is a redaction,
///   checked and applied as tuwunel applies one (`RedactionRoutes.swift`).
/// - A kick is a leave event of the target that the kicker writes; only a joined user kicks, and only a user who is
///   joined, invited or knocking (a knock denied) is kicked: a kick of a user who already left (a kick repeated after
///   a lost response) is 403 `M_FORBIDDEN`, the code of a real refusal too, as from tuwunel. The model checks no power
///   levels, as for its other membership changes.
/// - `GET /rooms/{roomId}/state/{type}/{stateKey}` answers the content, or with `format=event` the whole client event
///   (`event_id`, `room_id`, `sender`, `type`, `state_key`, `content`, `origin_server_ts`), as tuwunel does.
/// - `GET /joined_rooms` lists the rooms the caller is joined to, in creation order.
/// - `GET /rooms/{roomId}/members` gives the room's current member events, each with its `room_id`, to a caller who may
///   read its state, and 403 `M_FORBIDDEN` to anyone else, as tuwunel does; an `at` position is not modelled (the list
///   is always the current one), so a test that depends on a historical member list needs tuwunel.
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
        let version = try Self.requestedVersion(body.field("room_version"))
        let creator = device.user
        let room = newRoomId(version: version)
        rooms[room] = RoomRecord(id: room)
        roomOrder.append(room)
        var creation = body.field("creation_content") ?? .members([])
        if version.createNamesTheCreator {
            creation = creation.setting("creator", to: .string(creator))
        }
        creation = creation.setting("room_version", to: .string(version.text))
        append(to: room, sender: creator, type: "m.room.create", stateKey: "", content: creation, now: now)
        append(
            to: room, sender: creator, type: "m.room.member", stateKey: creator,
            content: memberContent("join", of: creator), now: now)
        append(
            to: room, sender: creator, type: "m.room.power_levels", stateKey: "",
            content: Self.powerLevels(of: version, creator: creator), now: now)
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
            let block: JSONValue = .members([ModelMember("body", .string(topic))])
            append(
                to: room, sender: creator, type: "m.room.topic", stateKey: "",
                content: .members([
                    ModelMember("m.topic", .members([ModelMember("m.text", .array([block]))])),
                    ModelMember("topic", .string(topic)),
                ]), now: now)
        }
        let direct = body.field("is_direct") == .bool(true)
        for invitee in body.field("invite")?.arrayElements?.compactMap(\.textValue) ?? [] {
            let content = memberContent("invite", of: invitee)
            append(
                to: room, sender: creator, type: "m.room.member", stateKey: invitee,
                content: direct ? content.setting("is_direct", to: .bool(true)) : content, now: now)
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

    /// `POST /rooms/{roomId}/leave`: a leave event from a join, an invite or a knock, else a `LocalLeave`; 200 either
    /// way.
    mutating func leave(_ room: String, by device: DeviceRef, now: ServerInstant) -> ServerResponse {
        let user = device.user
        if let record = rooms[room], ["join", "invite", "knock"].contains(record.membership(of: user)) {
            append(
                to: room, sender: user, type: "m.room.member", stateKey: user, content: memberContent("leave", of: user),
                now: now)
        } else {
            let marker = EventRecord(
                eventId: newEventId(), position: nextPosition(), sender: user, type: "m.room.member", stateKey: user,
                content: .members([ModelMember("membership", "leave")]), originServerTs: now.milliseconds,
                transaction: nil)
            localLeaves.append(LocalLeave(user: user, room: room, marker: marker))
        }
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
            throw .forbidden("You must be joined in the room you are trying to invite from.")
        }
        guard !["join", "ban"].contains(record.membership(of: invitee)) else {
            throw .forbidden("Auth check failed: cannot invite user that is joined or banned")
        }
        append(
            to: room, sender: device.user, type: "m.room.member", stateKey: invitee,
            content: memberContent("invite", of: invitee), now: now)
        return .ok(.members([]))
    }

    /// `POST /rooms/{roomId}/kick`: the target's leave event, written by the kicker, with the request's reason.
    mutating func kick(_ room: String, _ request: ModelRequest, by device: DeviceRef, now: ServerInstant)
        throws(ModelRefusal) -> ServerResponse
    {
        let body = try request.requireJSON()
        guard let target = body.field("user_id")?.textValue else {
            throw .badJSON("user_id is missing")
        }
        guard let record = rooms[room], record.membership(of: device.user) == "join" else {
            throw .forbidden("You must be joined in the room you are trying to kick from.")
        }
        guard ["join", "invite", "knock"].contains(record.membership(of: target)) else {
            throw .forbidden("Auth check failed: cannot kick a user who is not joined, invited or knocking")
        }
        var members = [ModelMember("membership", "leave")]
        if let reason = body.field("reason")?.textValue {
            members.append(ModelMember("reason", .string(reason)))
        }
        append(to: room, sender: device.user, type: "m.room.member", stateKey: target, content: .members(members), now: now)
        return .ok(.members([]))
    }

    /// `POST /rooms/{roomId}/ban`: the target's membership becomes `ban` with the reason given, whatever it was (a user
    /// who never joined can be banned too); the caller must be joined. A request no route answers parks for the test's
    /// scripts, so without this a ban never answered (N28L-29).
    mutating func ban(_ room: String, _ request: ModelRequest, by device: DeviceRef, now: ServerInstant)
        throws(ModelRefusal) -> ServerResponse
    {
        let body = try request.requireJSON()
        guard let target = body.field("user_id")?.textValue else {
            throw .badJSON("user_id is missing")
        }
        guard let record = rooms[room], record.membership(of: device.user) == "join" else {
            throw .forbidden("You must be joined in the room you are trying to ban from.")
        }
        guard record.membership(of: target) != "ban" else {
            throw .forbidden("\(target) is already banned from the room.")
        }
        var members = [ModelMember("membership", "ban")]
        if let reason = body.field("reason")?.textValue {
            members.append(ModelMember("reason", .string(reason)))
        }
        append(to: room, sender: device.user, type: "m.room.member", stateKey: target, content: .members(members), now: now)
        return .ok(.members([]))
    }

    /// `POST /rooms/{roomId}/unban`: a banned target's membership becomes `leave`; a target who is not banned is refused.
    mutating func unban(_ room: String, _ request: ModelRequest, by device: DeviceRef, now: ServerInstant)
        throws(ModelRefusal) -> ServerResponse
    {
        let body = try request.requireJSON()
        guard let target = body.field("user_id")?.textValue else {
            throw .badJSON("user_id is missing")
        }
        guard let record = rooms[room], record.membership(of: device.user) == "join" else {
            throw .forbidden("You must be joined in the room you are trying to unban from.")
        }
        guard record.membership(of: target) == "ban" else {
            throw .forbidden("\(target) is not banned from the room.")
        }
        var members = [ModelMember("membership", "leave")]
        if let reason = body.field("reason")?.textValue {
            members.append(ModelMember("reason", .string(reason)))
        }
        append(to: room, sender: device.user, type: "m.room.member", stateKey: target, content: .members(members), now: now)
        return .ok(.members([]))
    }

    /// `GET /rooms/{roomId}/members`: the room's current member events.
    func members(_ room: String, by device: DeviceRef) throws(ModelRefusal) -> ServerResponse {
        guard let record = rooms[room], record.maySeeState(device.user) else {
            throw .forbidden("You don't have permission to view this room.")
        }
        let members = record.events(of: record.state).filter { $0.type == "m.room.member" }
        return .ok(.members([ModelMember("chunk", .array(members.map { $0.clientEvent(for: device.user, in: room) }))]))
    }

    /// `GET /joined_rooms`: the rooms the caller is joined to, in creation order.
    func joinedRooms(of device: DeviceRef) -> ServerResponse {
        let joined = roomOrder.filter { rooms[$0]?.membership(of: device.user) == "join" }
        return .ok(.members([ModelMember("joined_rooms", .array(joined.map(JSONValue.string)))]))
    }

    /// `PUT /rooms/{roomId}/send/{eventType}/{txnId}`; an `m.room.redaction` is checked and applied as a redaction
    /// (`RedactionRoutes.swift`).
    mutating func send(
        _ room: String, type: String, transactionId: String, _ request: ModelRequest, by device: DeviceRef,
        now: ServerInstant
    ) throws(ModelRefusal) -> ServerResponse {
        let transaction = EventTransaction(device: device, id: transactionId)
        if let sent = sentTransactions[transaction] {
            return .ok(.members([ModelMember("event_id", .string(sent))]))
        }
        let content = try request.requireJSON()
        guard let record = rooms[room] else {
            throw .roomNotHeld
        }
        guard record.membership(of: device.user) == "join" else {
            throw .forbidden("Auth check failed: sender's membership is not `join`")
        }
        if type == "m.room.redaction" {
            let redaction = try writeRedaction(
                in: record.id, of: content.field("redacts")?.textValue, content: content, by: device.user,
                transaction: transaction, now: now)
            return .ok(.members([ModelMember("event_id", .string(redaction))]))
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
        guard let record = rooms[room] else {
            throw .roomNotHeld
        }
        guard record.membership(of: device.user) == "join" else {
            throw .forbidden("Auth check failed: sender's membership is not `join`")
        }
        let eventId = append(to: record.id, sender: device.user, type: type, stateKey: stateKey, content: content, now: now)
        return .ok(.members([ModelMember("event_id", .string(eventId))]))
    }

    /// `GET /rooms/{roomId}/state/{eventType}/{stateKey}`, and `GET /rooms/{roomId}/state` when `type` is absent.
    func getState(_ room: String, type: String?, stateKey: String, format: String? = nil, by device: DeviceRef) throws(ModelRefusal)
        -> ServerResponse
    {
        guard let record = rooms[room], record.maySeeState(device.user) else {
            guard type != nil else {
                throw .forbidden("You don't have permission to view the room state.")
            }
            throw .notFound("M_NOT_FOUND: You don't have permission to view this room.")
        }
        guard let type else {
            return .ok(.array(record.events(of: record.state).map { $0.clientEvent(for: device.user, in: room) }))
        }
        guard let index = record.state[StateKey(type: type, key: stateKey)] else {
            throw .notFound("M_NOT_FOUND: State event not found.")
        }
        return .ok(format == "event" ? record.events[index].clientEvent(for: device.user, in: room) : record.events[index].content)
    }

    /// The version a `createRoom` or `upgrade` request names (`room_version`, `new_version`): version 12 when it names
    /// none, else the named one if tuwunel serves it; a value that is not a string is 400 `M_BAD_JSON`, as ruma reads it.
    static func requestedVersion(_ named: JSONValue?) throws(ModelRefusal) -> ModelRoomVersion {
        guard let named else {
            return .v12
        }
        guard let text = named.textValue else {
            throw .badJSON("invalid type: expected a room version string")
        }
        guard let version = ModelRoomVersion(requested: text) else {
            throw .unsupportedRoomVersion
        }
        return version
    }

    /// The power levels of a new room of `version` made by `creator`: from version 12 the creator, whose power is above
    /// every level, is listed nowhere and `m.room.tombstone` needs 150; before it the creator is listed at 100 and
    /// `m.room.tombstone` needs 100, as tuwunel's `default_power_levels_content` writes them.
    static func powerLevels(of version: ModelRoomVersion, creator: String) -> JSONValue {
        let users: JSONValue = version.privilegesCreators ? .members([]) : .members([ModelMember(creator, 100)])
        return .members([
            ModelMember("ban", 50),
            ModelMember(
                "events",
                .members([
                    ModelMember("m.room.encryption", 100), ModelMember("m.room.history_visibility", 100),
                    ModelMember("m.room.power_levels", 100), ModelMember("m.room.server_acl", 100),
                    ModelMember("m.room.tombstone", version.privilegesCreators ? 150 : 100),
                ])),
            ModelMember("events_default", 0), ModelMember("invite", 0), ModelMember("kick", 50), ModelMember("redact", 50),
            ModelMember("state_default", 50), ModelMember("users", users), ModelMember("users_default", 0),
        ])
    }
}
