import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// `m.recent_emoji` follows what the user sends, through the production runtime (`ProcessRuntime` over tuwunel,
/// `recent_emoji.md`, DC 13.3): a reaction or a message submitted to the account's inbox as the window submits it is
/// sent, and the runtime records each emoji it used in the server's document, which another client of the user reads.
@Suite(.serialized, .scratchDirectory)
struct RecentEmojiRuntimeTests {
    /// The document the user's other client left: the party popper used three times, the thumbs up once, then an
    /// entry no schema allows.
    static let seeded: JSONValue = [
        "recent_emoji": [["emoji": "🎉", "total": 3], ["emoji": "👍", "total": 1], ["emoji": "💥", "total": -2]],
    ]

    /// A reaction moves its key to the front with its total incremented, and the entry that does not conform is
    /// dropped; a message then records each distinct emoji of its body, so the last new one ends up first.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func reactionsAndMessagesSentThroughTheRuntimeUpdateRecentEmoji() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let device = try await scenario.signIn("emoji")
            let room = try await scenario.emojiRoom(as: device)
            let target = try await scenario.sendText("lunch at noon?", in: room, as: device)
            try await scenario.putAccountData("m.recent_emoji", Self.seeded, as: device)
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let owner = try await scenario.owner(of: device, in: runtime)
            try await eventually("the runtime stored the room", timeout: .seconds(60)) { try await EmojiRoomProbe.isStored(room, in: owner.readers) }

            // Act
            _ = try await owner.submitter.submit(try Command(try Self.reaction("👍", to: target, in: room), lane: .serial(.room(room)), origin: .ui))
            let afterReaction = try await scenario.recentEmoji(of: device, once: { $0.first?.emoji == "👍" })
            _ = try await owner.submitter.submit(try Command(try Self.text("🌮 for 🎉 and 🌮", in: room), lane: .serial(.room(room)), origin: .ui))
            let afterMessage = try await scenario.recentEmoji(of: device, once: { $0.first?.emoji == "🎉" && $0.count == 3 })
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(afterReaction == [RecentUse(emoji: "👍", total: 2), RecentUse(emoji: "🎉", total: 3)])
            #expect(afterMessage == [RecentUse(emoji: "🎉", total: 4), RecentUse(emoji: "🌮", total: 1), RecentUse(emoji: "👍", total: 2)])
        }
    }

    /// The reaction of `key` to `target`, as Room › React builds it.
    static func reaction(_ key: String, to target: EventId, in room: RoomId) throws -> SendRoomEventCommand {
        let relation: JSONValue = ["rel_type": "m.annotation", "event_id": .string(target.rawValue), "key": .string(key)]
        return SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try EventType("m.reaction"),
            content: JSONObject(members: [JSONObject.Member(key: "m.relates_to", value: relation)]), kind: .reaction, target: .event(target))
    }

    /// A text message of `body`, as the composer sends it.
    static func text(_ body: String, in room: RoomId) throws -> SendRoomEventCommand {
        SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body))]))
    }
}

/// One entry of `m.recent_emoji` as the server holds it.
struct RecentUse: Sendable, Equatable {
    /// The emoji.
    let emoji: String
    /// Its total, absent when the entry has none that is a number.
    let total: Int64?
}

extension RuntimeScenario {
    /// Creates an unencrypted private room as `device`'s user, directly at the server; returns its ID.
    func emojiRoom(as device: RuntimeDevice) async throws -> RoomId {
        let created = try await HarnessHTTP(baseURL: instance.baseURL).send(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": "emoji", "preset": "private_chat"]),
            bearer: device.user.accessToken
        ).requiring(status: 200..<300, path: "createRoom")
        return try RoomId(try created.document().root.decode(String.self, at: "room_id"))
    }

    /// Sends a text message of `body` into `room` as `device`'s user, directly at the server; returns its event ID.
    func sendText(_ body: String, in room: RoomId, as device: RuntimeDevice) async throws -> EventId {
        let encodedRoom = room.rawValue.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "!:"))) ?? room.rawValue
        let sent = try await HarnessHTTP(baseURL: instance.baseURL).send(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(encodedRoom)/send/m.room.message/\(UUID().uuidString)",
                body: ["msgtype": "m.text", "body": .string(body)]),
            bearer: device.user.accessToken
        ).requiring(status: 200..<300, path: "send")
        return try EventId(try sent.document().root.decode(String.self, at: "event_id"))
    }

    /// Replaces the global account data of `type` for `device`'s user, as another client of the user does.
    func putAccountData(_ type: String, _ content: JSONValue, as device: RuntimeDevice) async throws {
        _ = try await HarnessHTTP(baseURL: instance.baseURL).send(
            RawAdminRequest(method: .put, path: accountDataPath(type, of: device), body: content), bearer: device.user.accessToken
        ).requiring(status: 200..<300, path: "account_data")
    }

    /// The server's `m.recent_emoji` of `device`'s user once `condition` holds for its entries.
    func recentEmoji(of device: RuntimeDevice, once condition: @escaping @Sendable ([RecentUse]) -> Bool) async throws -> [RecentUse] {
        try await eventuallyFinds("m.recent_emoji reaches the expected order", timeout: .seconds(90), interval: .milliseconds(200)) {
            let response = try await HarnessHTTP(baseURL: instance.baseURL).send(
                RawAdminRequest(method: .get, path: accountDataPath("m.recent_emoji", of: device)), bearer: device.user.accessToken)
            guard response.status == 200 else {
                return nil
            }
            let entries = try response.document().root.member("recent_emoji").elements().map { entry in
                RecentUse(emoji: try entry.decode(String.self, at: "emoji"), total: try? entry.decode(Int64.self, at: "total"))
            }
            return condition(entries) ? entries : nil
        }
    }

    /// The path of `device`'s user's global account data of `type`.
    private func accountDataPath(_ type: String, of device: RuntimeDevice) -> String {
        let user = device.user.userID.rawValue.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "@:"))) ?? ""
        return "/_matrix/client/v3/user/\(user)/account_data/\(type)"
    }
}

/// Whether the store knows a room.
private enum EmojiRoomProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The number of rows.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }

    /// Whether `room` has its `room_meta` row on a fresh snapshot of `readers`.
    static func isStored(_ room: RoomId, in readers: ReaderPool) async throws -> Bool {
        try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(EmojiRoomProbe.ofRoom, room.rawValue).first ?? 0 }.value > 0
    }
}
