import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import Foundation

/// Rooms shared with nio peers, and Alice's device keys on the server.
extension EngineFixture {
    /// Joins `room` as Alice directly on the server.
    func join(_ room: RoomId) async throws {
        _ = try await net.instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: [:]), as: net.alice)
            .requiring(status: 200..<300, path: "join")
    }

    /// Invites `user` to `room` as Alice directly on the server.
    func invite(_ user: UserId, to room: RoomId) async throws {
        _ = try await net.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/invite", body: ["user_id": .string(user.rawValue)]), as: net.alice
        ).requiring(status: 200..<300, path: "invite")
    }

    /// A room `peer` created (encrypted when asked) with Alice invited and joined.
    func sharedRoom(with peer: NioPeer, encrypted: Bool) async throws -> RoomId {
        let room = try await peer.createRoom(name: "Shared", encryption: encrypted ? .encrypted : .plain, invite: [alice])
        try await join(room)
        try await peer.syncOnce()
        return room
    }

    /// A direct `/sync` to tuwunel as Alice, bypassing the proxy: the next token after `since` (for crafted
    /// replacement responses that must carry a token the server accepts).
    func nextToken(after since: SyncToken) async throws -> SyncToken {
        let response = try await net.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/sync", query: ["since": since.rawValue, "timeout": "0"]), as: net.alice
        ).requiring(status: 200..<300, path: "sync")
        return try SyncToken(try response.document().root.decode(String.self, at: "next_batch"))
    }
}

/// Alice's device on the server.
extension EngineOwner {
    /// Uploads Alice's device keys and first one-time keys (the intent the Olm account's creation queued).
    func publishDeviceKeys() async throws {
        try await settleIntents(prefix: "e2ee.uploadKeys")
    }
}

/// nio commands the engine tests use beyond the base wrapper.
extension NioPeer {
    /// Sends an event of `type` with `content` (encrypted when the room is) and returns its ID.
    @discardableResult
    func sendEvent(_ type: String, _ content: JSONValue, to room: RoomId) async throws -> EventId {
        let result = try await peer.send("send_event", ["room": .string(room.rawValue), "type": .string(type), "content": content])
        return try result.decode(EventId.self, at: "event_id")
    }

    /// Redacts `event` in `room`.
    @discardableResult
    func redact(_ event: EventId, in room: RoomId) async throws -> EventId {
        let result = try await peer.send("redact", ["room": .string(room.rawValue), "event_id": .string(event.rawValue)])
        return try result.decode(EventId.self, at: "event_id")
    }

    /// Sends a reply into the thread of `root`.
    @discardableResult
    func sendThreadReply(_ body: String, root: EventId, to room: RoomId) async throws -> EventId {
        try await sendEvent(
            "m.room.message",
            [
                "msgtype": "m.text", "body": .string(body),
                "m.relates_to": ["rel_type": "m.thread", "event_id": .string(root.rawValue), "is_falling_back": true, "m.in_reply_to": ["event_id": .string(root.rawValue)]],
            ], to: room)
    }

    /// Edits `event` with a replacement whose new body is `body`.
    @discardableResult
    func edit(_ event: EventId, to body: String, in room: RoomId) async throws -> EventId {
        try await sendEvent(
            "m.room.message",
            [
                "msgtype": "m.text", "body": .string("* " + body), "m.new_content": ["msgtype": "m.text", "body": .string(body)],
                "m.relates_to": ["rel_type": "m.replace", "event_id": .string(event.rawValue)],
            ], to: room)
    }
}
