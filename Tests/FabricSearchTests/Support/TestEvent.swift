import FabricSearch
import FabricCore
import FabricJSON

/// One event a test stores, with the exact bytes it is stored as.
struct TestEvent: Sendable {
    /// The event ID.
    let id: EventId
    /// The outer type.
    let type: String
    /// The sender.
    let sender: UserId
    /// `origin_server_ts`.
    let timestamp: Int64
    /// The stored bytes.
    let raw: [UInt8]
    /// Whether the event failed its type's grammar when received (`event.decode = 3`).
    let malformed: Bool

    /// An event of `type` with `content`.
    init(id: EventId, type: String, sender: UserId = SearchStore.bob, timestamp: Int64, content: JSONValue, malformed: Bool = false) {
        self.id = id
        self.type = type
        self.sender = sender
        self.timestamp = timestamp
        self.malformed = malformed
        raw = JSONValue.object(
            JSONObject(members: [
                .init(key: "event_id", value: .string(id.rawValue)), .init(key: "type", value: .string(type)),
                .init(key: "sender", value: .string(sender.rawValue)),
                .init(key: "origin_server_ts", value: .number(JSONNumber(timestamp))), .init(key: "content", value: content),
            ])
        ).encoded()
    }

    /// An `m.text` message.
    static func text(_ name: String, _ body: String, at timestamp: Int64) -> TestEvent {
        TestEvent(id: TestIDs.event(name), type: "m.room.message", timestamp: timestamp, content: ["msgtype": "m.text", "body": .string(body)])
    }

    /// An `m.text` message with an HTML body.
    static func html(_ name: String, body: String, html: String, at timestamp: Int64) -> TestEvent {
        TestEvent(
            id: TestIDs.event(name), type: "m.room.message", timestamp: timestamp,
            content: ["msgtype": "m.text", "body": .string(body), "format": "org.matrix.custom.html", "formatted_body": .string(html)])
    }

    /// An edit of `target` whose new body is `body`.
    static func edit(_ name: String, of target: TestEvent, body: String, at timestamp: Int64) -> TestEvent {
        TestEvent(
            id: TestIDs.event(name), type: "m.room.message", timestamp: timestamp,
            content: [
                "msgtype": "m.text", "body": .string("* \(body)"), "m.new_content": ["msgtype": "m.text", "body": .string(body)],
                "m.relates_to": ["rel_type": "m.replace", "event_id": .string(target.id.rawValue)],
            ])
    }

    /// An `m.room.encrypted` event whose plaintext a test supplies later.
    static func encrypted(_ name: String, at timestamp: Int64) -> TestEvent {
        TestEvent(
            id: TestIDs.event(name), type: "m.room.encrypted", timestamp: timestamp,
            content: [
                "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": .string("AwgA\(name)"), "session_id": "session",
                "sender_key": "key", "device_id": "DEVICE",
            ])
    }

    /// An `m.room.message` that failed its grammar (no `body`).
    static func malformed(_ name: String, at timestamp: Int64) -> TestEvent {
        TestEvent(id: TestIDs.event(name), type: "m.room.message", timestamp: timestamp, content: ["msgtype": "m.text"], malformed: true)
    }
}
