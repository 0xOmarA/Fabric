import FabricCore
import FabricJSON
import FabricTestHarness

/// One trigger per event kind built (agent access 17.6): what a counterpart does at the server that makes Fabric's
/// production composition produce the kind for alice, never through a Fabric host. Each fires once per call and ends
/// with `counterpartActed()`, so the owner has read the news and an agent that observes the app's commits has heard of
/// them before a `wait_for_events` reads it. The fixtures' kinds come with their
/// fixtures (`fixture_bumped`, `fixture_reacted`, `fixture_device_ping` and `fixture_account_data`, W12.7m).
enum EventTrigger: String, Sendable, CaseIterable, CustomStringConvertible {
    /// nio's bob sends a text in the plain room: `message`.
    case message
    /// nio's bob sends a pill and `m.mentions` for alice in the plain room: `mention`.
    case mention
    /// bob invites alice to a new room: `invite`.
    case invite
    /// carol starts a direct chat with alice: `new_direct_chat`.
    case newDirectChat = "new_direct_chat"
    /// bob renames the plain room: `conversation_renamed`.
    case renamed = "conversation_renamed"
    /// bob changes his display name, which changes his member event in the plain room, the separated room and every
    /// scratch room: one `display_name_changed`, folded.
    case displayNameChanged = "display_name_changed"
    /// carol joins the plain room and leaves it: `membership_changed`.
    case membershipChanged = "membership_changed"

    /// The event kind the trigger produces.
    var kind: String {
        rawValue
    }

    /// The trigger's name in a test's report.
    var description: String {
        rawValue
    }
}

extension MCPScenario {
    /// Fires `trigger` once at the server, then `counterpartActed()`.
    func fire(_ trigger: EventTrigger) async throws {
        let alice = world.alice.user.userID.rawValue
        let count = await parts.freshName()
        switch trigger {
        case .message:
            let bob = try await nio(.bob)
            _ = try await bob.sendText(rig.tenant.name("Trigger message \(count)"), to: world.plainRoom)
        case .mention:
            let bob = try await nio(.bob)
            let content: JSONObject = [
                "msgtype": "m.text", "body": .string("Hello \(alice)"), "format": "org.matrix.custom.html",
                "formatted_body": .string("Hello <a href=\"https://matrix.to/#/\(alice)\">alice</a>"), "m.mentions": ["user_ids": [.string(alice)]],
            ]
            _ = try await bob.peer.send("send_event", ["room": .string(world.plainRoom.rawValue), "type": "m.room.message", "content": .object(content)])
        case .invite:
            let created = try await rig.tenant.request(
                RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": .string(count), "invite": [.string(alice)]]), as: world.bob
            ).requiring(status: 200..<300, path: "createRoom")
            await rig.tenant.claim(try created.document().root.decode(RoomId.self, at: "room_id"))
        case .newDirectChat:
            let carol = try await nio(.carol)
            let room = try await carol.peer.send("create_room", ["is_direct": true, "invite": [.string(alice)]]).decode(RoomId.self, at: "room_id")
            await rig.tenant.claim(room)
        case .renamed:
            try await request(.put, "/_matrix/client/v3/rooms/\(world.plainRoom.rawValue)/state/m.room.name/", ["name": .string(count)], as: world.bob)
        case .displayNameChanged:
            try await request(.put, "/_matrix/client/v3/profile/\(world.bob.userID.rawValue)/displayname", ["displayname": .string(count)], as: world.bob)
        case .membershipChanged:
            try await request(.post, "/_matrix/client/v3/rooms/\(world.plainRoom.rawValue)/invite", ["user_id": .string(world.carol.userID.rawValue)], as: world.bob)
            let carol = try await nio(.carol)
            try await carol.join(world.plainRoom)
            try await carol.leave(world.plainRoom)
        }
        try await counterpartActed()
    }

    /// The kinds of the events a `wait_for_events` from `cursor` returns at once through `client`, in order, and the
    /// cursor after them.
    func eventKinds(after cursor: String, through client: MCPClientPeer) async throws -> (kinds: [String], cursor: String) {
        let answer = try await client.callTool("wait_for_events", arguments: ["after": .string(cursor), "timeout_seconds": 0])
        let structured = try answer.member("structured")
        let kinds = try structured.member("events").elements().map { try $0.decode(String.self, at: "kind") }
        return (kinds, try structured.decode(String.self, at: "cursor"))
    }

    /// A cursor from now (`wait_for_events` with `timeout_seconds: 0`).
    func eventCursor(through client: MCPClientPeer) async throws -> String {
        try await client.callTool("wait_for_events", arguments: ["timeout_seconds": 0]).member("structured").decode(String.self, at: "cursor")
    }

    /// One request at tuwunel as `account`, required to succeed.
    private func request(_ method: HTTPMethod, _ path: String, _ body: JSONObject, as account: TestAccount) async throws {
        _ = try await rig.tenant.request(RawAdminRequest(method: method, path: path, body: .object(body)), as: account).requiring(status: 200..<300, path: path)
    }
}
