import FabricCore
import FabricJSON

/// Room upgrades, as tuwunel 1.9.3 makes them (`api/client/room/upgrade.rs`), so a tombstoned room and its successor
/// are made by the in-process server rather than written event by event (DESIGN.md 5.2 row 12; EI T6).
///
/// `POST /rooms/{roomId}/upgrade` with `new_version` (and, for a version 12 successor, optional `additional_creators`):
/// - A `new_version` that is missing or not a string is 400 `M_BAD_JSON`, one tuwunel does not serve 400
///   `M_UNSUPPORTED_ROOM_VERSION`, both before any permission; a caller who is not joined, or whose power does not reach
///   the level of `m.room.tombstone`, is 403 `M_FORBIDDEN` (`user_can_tombstone`), a room the server does not hold too.
/// - The successor's `m.room.create` is the old one's content without `creator`, with `room_version` and `predecessor`:
///   for a version 12 successor `{room_id}` alone and the request's `additional_creators` (sorted, repeats dropped) in
///   place of the old ones; before 12 `{room_id, event_id}` naming the old room's latest event, with `creator` the
///   upgrader up to version 10. Then, all by the upgrader: its own join (its old member content, membership `join`), the
///   old room's power levels, join rules, history visibility, guest access, topic, avatar, name, encryption and server
///   ACL as far as it has them, and its `m.space.parent` pieces (and `m.space.child`, when the old room is a space) with
///   `via` set to the upgrader's server. Power levels moving to version 12 drop the creators from `users` and need 150
///   for `m.room.tombstone`; moving from 12 to an older version list the old room's creators at 1000.
/// - The old room gets the tombstone (`body` "This room has been upgraded.", `replacement_room`) and power levels whose
///   `events_default` and `invite` are the greater of 50 and `users_default` + 1, so nobody below that speaks or invites.
/// - The answer is `{"replacement_room": ...}`. Other members are not moved: each joins the successor itself as its join
///   rules allow. tuwunel also moves local aliases and the upgrader's room push rule; the model keeps neither.
extension ModelState {
    /// `POST /rooms/{roomId}/upgrade`.
    mutating func upgrade(_ room: String, _ request: ModelRequest, by device: DeviceRef, now: ServerInstant) throws(ModelRefusal)
        -> ServerResponse
    {
        let body = try request.requireJSON()
        guard let named = body.field("new_version") else {
            throw .badJSON("missing field `new_version`")
        }
        let version = try Self.requestedVersion(named)
        let upgrader = device.user
        guard let old = rooms[room], old.membership(of: upgrader) == "join",
            old.user(upgrader, reaches: old.level(forState: "m.room.tombstone"))
        else {
            throw .forbidden("You are not permitted to upgrade the room.")
        }
        let additional = Set(body.field("additional_creators")?.arrayElements?.compactMap(\.textValue) ?? []).sorted()
        let successor = newRoomId(version: version)
        rooms[successor] = RoomRecord(id: successor)
        roomOrder.append(successor)
        append(
            to: successor, sender: upgrader, type: "m.room.create", stateKey: "",
            content: Self.successorCreate(of: old, version: version, upgrader: upgrader, additional: additional), now: now)
        let member = old.content("m.room.member", upgrader) ?? .members([])
        append(
            to: successor, sender: upgrader, type: "m.room.member", stateKey: upgrader,
            content: member.removing(["join_authorised_via_users_server"]).setting("membership", to: "join"), now: now)
        let transferred = [
            "m.room.power_levels", "m.room.join_rules", "m.room.history_visibility", "m.room.guest_access", "m.room.topic",
            "m.room.avatar", "m.room.name", "m.room.encryption", "m.room.server_acl",
        ]
        for type in transferred {
            guard let content = old.content(type) else {
                continue
            }
            let moved =
                type == "m.room.power_levels"
                ? Self.successorPowerLevels(content, of: old, version: version, upgrader: upgrader, additional: additional) : content
            append(to: successor, sender: upgrader, type: type, stateKey: "", content: moved, now: now)
        }
        let isSpace = old.content("m.room.create")?.field("type")?.textValue == "m.space"
        let via: JSONValue = .array([.string(serverName)])
        for type in ["m.space.parent"] + (isSpace ? ["m.space.child"] : []) {
            for piece in old.state.filter({ $0.key.type == type }).sorted(by: { $0.value < $1.value }) {
                append(
                    to: successor, sender: upgrader, type: type, stateKey: piece.key.key,
                    content: old.events[piece.value].content.setting("via", to: via), now: now)
            }
        }
        append(
            to: room, sender: upgrader, type: "m.room.tombstone", stateKey: "",
            content: .members([
                ModelMember("body", "This room has been upgraded."), ModelMember("replacement_room", .string(successor)),
            ]), now: now)
        if let levels = old.content("m.room.power_levels") {
            let floor = max(50, (levels.field("users_default")?.integerValue ?? 0) &+ 1)
            append(
                to: room, sender: upgrader, type: "m.room.power_levels", stateKey: "",
                content: levels.setting("events_default", to: .number(JSONNumber(floor))).setting("invite", to: .number(JSONNumber(floor))),
                now: now)
        }
        return .ok(.members([ModelMember("replacement_room", .string(successor))]))
    }

    /// The successor's `m.room.create` content.
    private static func successorCreate(of old: RoomRecord, version: ModelRoomVersion, upgrader: String, additional: [String])
        -> JSONValue
    {
        var content = (old.content("m.room.create") ?? .members([])).removing(["creator"])
        var predecessor = [ModelMember("room_id", .string(old.id))]
        if version.privilegesCreators {
            content = content.removing(["additional_creators"])
            if !additional.isEmpty {
                content = content.setting("additional_creators", to: .array(additional.map(JSONValue.string)))
            }
        } else {
            if let latest = old.events.last {
                predecessor.append(ModelMember("event_id", .string(latest.eventId)))
            }
            if version.createNamesTheCreator {
                content = content.setting("creator", to: .string(upgrader))
            }
        }
        return content.setting("predecessor", to: .members(predecessor)).setting("room_version", to: .string(version.text))
    }

    /// The old room's power levels `content` as the successor of `version` takes them.
    private static func successorPowerLevels(
        _ content: JSONValue, of old: RoomRecord, version: ModelRoomVersion, upgrader: String, additional: [String]
    ) -> JSONValue {
        if version.privilegesCreators {
            var levels = content
            if let users = content.field("users")?.objectMembers {
                let creators = Set(additional + [upgrader])
                levels = levels.setting(
                    "users", to: .members(users.filter { !creators.contains($0.key.rawValue) }.map { ModelMember($0.key.rawValue, $0.value) }))
            }
            let events = content.field("events") ?? .members([])
            if (events.field("m.room.tombstone")?.integerValue ?? 0) < 150 {
                levels = levels.setting("events", to: events.setting("m.room.tombstone", to: 150))
            }
            return levels
        }
        guard old.version.privilegesCreators else {
            return content
        }
        var users = content.field("users") ?? .members([])
        for creator in old.creators.sorted() {
            users = users.setting(creator, to: 1000)
        }
        return content.setting("users", to: users)
    }
}
