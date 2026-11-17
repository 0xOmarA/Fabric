import FabricAPI
import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// `get_message` as it ships (agent access 15; the owner's request of 2026-11-17): an approved client's calls over a
/// composed host whose runtime owns Alice's account, against an in-process homeserver that records every request.
/// Alice's grant leaves encrypted conversations out, she has a plain room and an encrypted one, each with a message.
@Suite(.scratchDirectory)
struct GetMessageCompositionTests {
    /// The plain room.
    static let plain = "!plain:fabric.test"
    /// The encrypted room, which the grant hides.
    static let secret = "!secret:fabric.test"

    /// A link into the conversation the grant hides and a link into no conversation at all answer the same, word for
    /// word, and neither asks the server anything: a program cannot tell from the answer, or from how long it took (no
    /// request in either), whether a message exists where it may not read. The breach this guards: a link resolved by
    /// fetching first would answer a hidden conversation's message differently, or only after a request.
    @Test func forbiddenAndUnknownConversationsAnswerAlikeWithNoRequest() async throws {
        // Arrange
        let world = try await Self.world(named: "get-message-forbidden")
        let before = world.world.host.server.exchanges.count

        // Act
        let hidden = await world.connection.call(10, "get_message", Self.arguments(Self.link(Self.secret, "$hidden")))[member: "result"]
        let afterHidden = world.world.host.server.exchanges.count
        let nowhere = await world.connection.call(11, "get_message", Self.arguments(Self.link("!nowhere:example.org", "$hidden")))[member: "result"]
        let afterNowhere = world.world.host.server.exchanges.count
        await world.world.stop(world.serving)

        // Assert
        #expect(hidden[member: "isError"] == true)
        #expect(hidden[member: "content"] == nowhere[member: "content"], "\(hidden) against \(nowhere)")
        #expect(Self.code(hidden) == "conversation_not_found")
        #expect(afterHidden == before)
        #expect(afterNowhere == before)
    }

    /// A message this Mac holds reads back from the store with no request, its link the one read_messages gives; one it
    /// does not hold, in the plain room, is asked of the user's own server once and comes back `held: false`; one the
    /// server does not have is `event_not_found`; a word and a room link are `not_a_message_link`.
    @Test func heldFetchedMissingAndNonLinks() async throws {
        // Arrange
        let world = try await Self.world(named: "get-message-read")
        let server = world.world.host.server
        server.answerAlways(
            RequestPattern(.get, "/_matrix/client/v3/rooms/%21plain%3Afabric.test/event/%24later"),
            with: .response(.ok(Self.message("$later", body: "fetched words", room: Self.plain))))
        server.answerAlways(
            RequestPattern(.get, "/_matrix/client/v3/rooms/%21plain%3Afabric.test/event/%24gone"),
            with: .response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "not found")))
        let page = await world.connection.call(9, "read_messages", ##"{"conversation":"!plain:fabric.test","limit":1}"##)[member: "result"]
        let before = server.exchanges.count

        // Act
        let held = await world.connection.call(10, "get_message", Self.arguments(Self.link(Self.plain, "$held")))[member: "result"]
        let afterHeld = server.exchanges.count
        let fetched = await world.connection.call(11, "get_message", Self.arguments(Self.link(Self.plain, "$later")))[member: "result"]
        let gone = await world.connection.call(12, "get_message", Self.arguments(Self.link(Self.plain, "$gone")))[member: "result"]
        let word = await world.connection.call(13, "get_message", Self.arguments("hello"))[member: "result"]
        let roomLink = await world.connection.call(14, "get_message", Self.arguments("https://matrix.to/#/%21plain%3Afabric.test"))[member: "result"]
        let fetches = server.exchanges.dropFirst(before).map(\.request.path).filter { $0.contains("/event/") }
        await world.world.stop(world.serving)

        // Assert
        let shown = held[member: "structuredContent"]
        #expect(shown[member: "message"][member: "id"] == "$held")
        #expect(shown[member: "message"][member: "text"] == "held words")
        #expect(shown[member: "held"] == true)
        #expect(shown[member: "conversation"][member: "id"] == .string(Self.plain))
        #expect(afterHeld == before)
        if case .array(let messages) = page[member: "structuredContent"][member: "messages"], let first = messages.first {
            #expect(first[member: "link"] == shown[member: "message"][member: "link"])
        } else {
            Issue.record("read_messages gave no message: \(page)")
        }
        #expect(fetched[member: "structuredContent"][member: "message"][member: "text"] == "fetched words")
        #expect(fetched[member: "structuredContent"][member: "held"] == false)
        #expect(Self.code(gone) == "event_not_found")
        #expect(Self.code(word) == "not_a_message_link")
        #expect(Self.code(roomLink) == "not_a_message_link")
        #expect(fetches == ["/_matrix/client/v3/rooms/%21plain%3Afabric.test/event/%24later", "/_matrix/client/v3/rooms/%21plain%3Afabric.test/event/%24gone"])
    }

    /// A composed world: Alice's plain room with `$held` and her encrypted room with `$hidden`, and a client approved
    /// Read Only with encrypted conversations left out.
    static func world(named name: String) async throws -> (world: CompositionWorld, serving: AccessServing, connection: InProcessClient) {
        let world = try await CompositionWorld.start(named: name)
        let serving = try await world.serve()
        let connection = serving.listener.open(clientNamed: CompositionWorld.client)
        _ = await connection.initialize()
        _ = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        try await world.settle()
        let approved = await world.send(
            "approveAgentClient", ["client": .string(CompositionWorld.client), "scope": "read", "options": ["encrypted": "excluded"]])
        try #require(approved[member: "ok"] == true)
        try await world.settle()
        try await world.syncs.answerNext(with: Self.rooms(next: "s2"))
        try await world.settle()
        return (world, serving, connection)
    }

    /// The `/sync` joining both rooms with one message each.
    static func rooms(next: String) -> JSONValue {
        func room(_ id: String, encrypted: Bool, message: String, body: String) -> JSONValue {
            var state: [JSONValue] = [
                Self.state("m.room.create", "", id: "$create-\(id.dropFirst(1).prefix(5))", content: ["room_version": "10"]),
                Self.state("m.room.member", "@alice:fabric.test", id: "$alice-\(id.dropFirst(1).prefix(5))", content: ["membership": "join"]),
            ]
            if encrypted {
                state.append(Self.state("m.room.encryption", "", id: "$enc-\(id.dropFirst(1).prefix(5))", content: ["algorithm": "m.megolm.v1.aes-sha2"]))
            }
            return ["state": ["events": .array(state)], "timeline": ["events": [Self.message(message, body: body, room: nil)], "limited": false]]
        }
        return [
            "next_batch": .string(next),
            "rooms": ["join": [JSONKey(plain): room(plain, encrypted: false, message: "$held", body: "held words"), JSONKey(secret): room(secret, encrypted: true, message: "$hidden", body: "hidden words")]],
        ]
    }

    /// A state event of Alice's.
    static func state(_ type: String, _ key: String, id: String, content: JSONValue) -> JSONValue {
        ["type": .string(type), "state_key": .string(key), "sender": "@alice:fabric.test", "event_id": .string(id), "origin_server_ts": 1_793_005_200_000, "content": content]
    }

    /// A text message of Bob's, with its `room_id` when `room` names one (as `GET /rooms/{roomId}/event/{eventId}` answers).
    static func message(_ id: String, body: String, room: String?) -> JSONValue {
        var event: JSONObject = [
            "type": "m.room.message", "sender": "@bob:fabric.test", "event_id": .string(id), "origin_server_ts": 1_793_005_260_000,
            "content": ["msgtype": "m.text", "body": .string(body)],
        ]
        if let room {
            event["room_id"] = .string(room)
        }
        return .object(event)
    }

    /// A matrix.to link to `event` in `room`, encoded as Copy Link writes it.
    static func link(_ room: String, _ event: String) -> String {
        let encode = { (text: String) in text.replacingOccurrences(of: "!", with: "%21").replacingOccurrences(of: ":", with: "%3A").replacingOccurrences(of: "$", with: "%24") }
        return "https://matrix.to/#/\(encode(room))/\(encode(event))"
    }

    /// The arguments of a call with `link`.
    static func arguments(_ link: String) -> String {
        String(decoding: JSONValue.object(["link": .string(link)]).encoded(), as: UTF8.self)
    }

    /// The code a tool error's text starts with.
    static func code(_ result: JSONValue) -> String? {
        guard result[member: "isError"] == true, case .array(let content) = result[member: "content"], case .string(let text) = content.first?[member: "text"] else {
            return nil
        }
        return text.split(separator: ":").first.map(String.init)
    }
}
