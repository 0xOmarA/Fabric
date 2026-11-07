import FabricCore
import FabricJSON

/// Knocking, as tuwunel 1.9.3 serves a local knock (`api/client/membership/knock.rs`, `service/membership/knock.rs`),
/// so a client's Ask to Join and a room's pending requests run on the in-process server (DESIGN.md 5.2 rows 14 and 22).
///
/// - `POST /knock/{roomIdOrAlias}` with an optional `reason` writes the caller's `knock` membership (the localpart as
///   display name, as the model's other memberships, and the reason when given) and answers the room ID. A user who is
///   invited or joined is refused with 403 `M_FORBIDDEN`, and so is a banned one; a user who already knocks is answered
///   200 and nothing is written, as tuwunel trusts a local knock. A room of a version before 7 is 403 `M_FORBIDDEN`
///   ("This room does not support knocking"), and a room whose join rule is not `knock` (or, from version 10,
///   `knock_restricted`) refuses the knock in its authorization rules, 403 `M_FORBIDDEN`. A room the server does not
///   hold, and any alias (the model keeps no aliases), is 404 `M_NOT_FOUND`, as tuwunel answers when it finds no create
///   event for a room or no local alias. `via` and `server_name` are not read: the model is one server.
/// - The knocker's next `/sync` lists the room under `rooms.knock` once, with `knock_state`: the stripped state tuwunel
///   keeps for a knock, the list an invite gets (`SyncRoute.swift`) with the knocker's own membership.
/// - A joined member invites a knocker to accept the knock (the invite route already admits any user who is neither
///   joined nor banned) and kicks one to deny it; a knocker leaves to withdraw it (`RoomRoutes.swift`).
extension ModelState {
    /// `POST /knock/{roomIdOrAlias}`.
    mutating func knock(_ target: String, _ request: ModelRequest, by device: DeviceRef, now: ServerInstant) throws(ModelRefusal)
        -> ServerResponse
    {
        let reason: String?
        switch request.json {
        case .value(let body): reason = body.field("reason")?.textValue
        case .notJSON: reason = nil
        }
        guard !target.hasPrefix("#") else {
            throw .notFound("Room with alias not found.")
        }
        guard let record = rooms[target] else {
            throw .notFound("No create event found")
        }
        let user = device.user
        let answer = ServerResponse.ok(.members([ModelMember("room_id", .string(target))]))
        switch record.membership(of: user) {
        case "invite":
            throw .forbidden("You cannot knock on a room you are already invited/accepted to.")
        case "join":
            throw .forbidden("You cannot knock on a room you are already joined in.")
        case "knock":
            return answer
        case "ban":
            throw .forbidden("You cannot knock on a room you are banned from.")
        default:
            break
        }
        let version = record.version
        guard version.takesKnocks else {
            throw .forbidden("This room does not support knocking.")
        }
        let joinRule = record.content("m.room.join_rules")?.field("join_rule")?.textValue
        guard joinRule == "knock" || (joinRule == "knock_restricted" && version.takesRestrictedKnocks) else {
            throw .forbidden("Auth check failed: join rule does not allow knocking")
        }
        var content = memberContent("knock", of: user)
        if let reason {
            content = content.setting("reason", to: .string(reason))
        }
        append(to: target, sender: user, type: "m.room.member", stateKey: user, content: content, now: now)
        return answer
    }
}
