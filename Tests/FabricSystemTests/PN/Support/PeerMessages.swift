import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// The messages nio sends in PN's scenarios: each through nio's own client, encrypted by nio whenever the room is, so
/// the Megolm traffic Fabric decrypts is a third party's (PN 4.1).
extension NioPeer {
    /// Sends `content` as an event of `type` into `room` (encrypted when the room is); returns its event ID.
    @discardableResult
    func send(_ type: String, _ content: JSONValue, to room: RoomId) async throws -> EventId {
        let result = try await peer.send("send_event", ["room": .string(room.rawValue), "type": .string(type), "content": content])
        return try result.decode(EventId.self, at: "event_id")
    }

    /// Sends a text message that mentions `user` intentionally (`m.mentions`, spec 1.7), which
    /// `.m.rule.is_user_mention` highlights.
    @discardableResult
    func sendMention(_ body: String, of user: UserId, to room: RoomId) async throws -> EventId {
        try await send(
            "m.room.message", ["msgtype": "m.text", "body": .string("\(user.rawValue) \(body)"), "m.mentions": ["user_ids": [.string(user.rawValue)]]],
            to: room)
    }

    /// Sends a text message whose body carries an `@room` and that mentions the room intentionally.
    @discardableResult
    func sendRoomMention(_ body: String, to room: RoomId) async throws -> EventId {
        try await send("m.room.message", ["msgtype": "m.text", "body": .string("@room \(body)"), "m.mentions": ["room": true]], to: room)
    }

    /// Sends a reply in the thread of `root`.
    @discardableResult
    func sendThreadReply(_ body: String, root: EventId, to room: RoomId) async throws -> EventId {
        try await send(
            "m.room.message",
            [
                "msgtype": "m.text", "body": .string(body),
                "m.relates_to": [
                    "rel_type": "m.thread", "event_id": .string(root.rawValue), "is_falling_back": true,
                    "m.in_reply_to": ["event_id": .string(root.rawValue)],
                ],
            ], to: room)
    }

    /// Sends an edit of `original` whose new body is `body`.
    @discardableResult
    func sendEdit(of original: EventId, body: String, to room: RoomId) async throws -> EventId {
        try await send(
            "m.room.message",
            [
                "msgtype": "m.text", "body": .string("* \(body)"), "m.new_content": ["msgtype": "m.text", "body": .string(body)],
                "m.relates_to": ["rel_type": "m.replace", "event_id": .string(original.rawValue)],
            ], to: room)
    }

    /// Redacts `event` in `room`.
    func redact(_ event: EventId, in room: RoomId) async throws {
        _ = try await peer.send("redact", ["room": .string(room.rawValue), "event_id": .string(event.rawValue)])
    }

    /// A raw client-server request as the peer's user.
    @discardableResult
    func raw(_ method: String, _ path: String, body: JSONValue? = nil) async throws -> JSONView {
        var arguments: [JSONObject.Member] = [JSONObject.Member(key: "method", value: .string(method)), JSONObject.Member(key: "path", value: .string(path))]
        if let body {
            arguments.append(JSONObject.Member(key: "body", value: body))
        }
        return try await peer.send("raw_request", .object(JSONObject(members: arguments)))
    }

    /// Sends `count` text messages into `room`, one after another, the `i`-th reading `BurstText.text(prefix, i)`;
    /// returns their event IDs.
    func sendBurst(_ count: Int, prefix: String, to room: RoomId, from first: Int = 0) async throws -> [EventId] {
        var events: [EventId] = []
        for index in first..<(first + count) {
            events.append(try await sendText(BurstText.text(prefix, index), to: room))
        }
        return events
    }
}

/// The texts of burst messages: the index in brackets, so no message's text contains another's.
enum BurstText {
    /// The text of message `index` of the burst `prefix`.
    static func text(_ prefix: String, _ index: Int) -> String {
        "\(prefix) [\(index)]"
    }
}
