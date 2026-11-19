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

    /// Review finding 1: in an encrypted conversation the grant shows, a clear message this Mac does not hold is fetched
    /// and says `not_encrypted`, as `read_messages` says it of a held one.
    @Test func fetchedClearMessageInAnEncryptedConversationIsMarked() async throws {
        // Arrange
        let world = try await Self.world(named: "get-message-clear", encrypted: "included")
        world.world.host.server.answerAlways(
            RequestPattern(.get, "/_matrix/client/v3/rooms/%21secret%3Afabric.test/event/%24clear"),
            with: .response(.ok(Self.message("$clear", body: "clear words", room: Self.secret))))

        // Act
        let fetched = await world.connection.call(10, "get_message", Self.arguments(Self.link(Self.secret, "$clear")))[member: "result"]
        await world.world.stop(world.serving)

        // Assert
        #expect(fetched[member: "structuredContent"][member: "held"] == false, "\(fetched)")
        #expect(fetched[member: "structuredContent"][member: "message"][member: "not_encrypted"] == true)
    }

    /// Review finding 2: a link that names its conversation by address resolves only against the addresses the store
    /// holds: the plain room's own address reads its message with no request, and an address the store does not know,
    /// on Alice's own server or another, answers word for word as a room ID nobody has, with no request either. The
    /// breach: an unknown address on Alice's own server looked up in her server's directory, so a program's link made
    /// the server hear of it.
    @Test func addressLinksResolveOnlyFromTheStore() async throws {
        // Arrange
        let world = try await Self.world(named: "get-message-address")
        world.world.host.server.answerAlways(
            RequestPattern(.get, "/_matrix/client/v3/directory/room/%23unheard%3Afabric.test"),
            with: .response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "not found")))
        let before = world.world.host.server.exchanges.count

        // Act
        let known = await world.connection.call(10, "get_message", Self.arguments("https://matrix.to/#/%23plain%3Aelsewhere.test/%24held"))[member: "result"]
        let unknown = await world.connection.call(11, "get_message", Self.arguments("https://matrix.to/#/%23anything%3Aother.example/%24held"))[member: "result"]
        let unknownOwn = await world.connection.call(13, "get_message", Self.arguments("https://matrix.to/#/%23unheard%3Afabric.test/%24held"))[member: "result"]
        let noRoom = await world.connection.call(12, "get_message", Self.arguments(Self.link("!nowhere:example.org", "$held")))[member: "result"]
        let requests = world.world.host.server.exchanges.dropFirst(before).map(\.request.path)
        await world.world.stop(world.serving)

        // Assert
        #expect(known[member: "structuredContent"][member: "message"][member: "id"] == "$held", "\(known)")
        #expect(unknown[member: "content"] == noRoom[member: "content"], "\(unknown) against \(noRoom)")
        #expect(unknownOwn[member: "content"] == noRoom[member: "content"], "\(unknownOwn) against \(noRoom)")
        #expect(Self.code(unknown) == "conversation_not_found")
        #expect(requests.isEmpty, "\(requests)")
    }

    /// Review finding 3: what the conversation hides from Alice the tool hides from the program: a held message of
    /// Eve's, whom she ignores, answers `event_not_found` with no request, and so does one of Eve's the server gives.
    @Test func ignoredSendersMessagesAreNotFoundHeldOrFetched() async throws {
        // Arrange
        let world = try await Self.world(named: "get-message-ignored")
        let server = world.world.host.server
        server.answerAlways(
            RequestPattern(.get, "/_matrix/client/v3/rooms/%21plain%3Afabric.test/event/%24eve-later"),
            with: .response(.ok(Self.message("$eve-later", body: "later ignored words", room: Self.plain, from: "@eve:fabric.test"))))
        let before = server.exchanges.count

        // Act
        let held = await world.connection.call(10, "get_message", Self.arguments(Self.link(Self.plain, "$ignored")))[member: "result"]
        let afterHeld = server.exchanges.count
        let fetched = await world.connection.call(11, "get_message", Self.arguments(Self.link(Self.plain, "$eve-later")))[member: "result"]
        await world.world.stop(world.serving)

        // Assert
        #expect(Self.code(held) == "event_not_found", "\(held)")
        #expect(afterHeld == before)
        #expect(Self.code(fetched) == "event_not_found", "\(fetched)")
    }

    /// A message asked of the server is charged at the server-read rate (burst 10) on top of the call's read charge
    /// (agent access 12.1; row 1 of the review of programs and links, 2026-11-17): ten fetches are asked, the eleventh
    /// answers `rate_limited` with no request, and a held message still reads at once. The breach: the fetch was charged
    /// as a store read only, so a program could ask the server 600 times a minute.
    @Test func fetchesAreChargedAtTheServerReadRate() async throws {
        // Arrange
        let world = try await Self.world(named: "get-message-rate")
        let server = world.world.host.server
        let fetch = RequestPattern(.get, "/_matrix/client/v3/rooms/%21plain%3Afabric.test/event/%24later")
        server.answerAlways(fetch, with: .response(.ok(Self.message("$later", body: "fetched words", room: Self.plain))))

        // Act
        var fetched: [JSONValue] = []
        for id in 0..<11 {
            fetched.append(await world.connection.call(10 + id, "get_message", Self.arguments(Self.link(Self.plain, "$later")))[member: "result"])
        }
        let held = await world.connection.call(30, "get_message", Self.arguments(Self.link(Self.plain, "$held")))[member: "result"]
        let asked = server.exchanges(matching: fetch).count
        await world.world.stop(world.serving)

        // Assert
        #expect(fetched.prefix(10).allSatisfy { $0[member: "structuredContent"][member: "held"] == false }, "\(fetched)")
        #expect(Self.code(fetched[10]) == "rate_limited", "\(fetched[10])")
        #expect(asked == 10)
        #expect(held[member: "structuredContent"][member: "held"] == true, "\(held)")
    }

    /// A message whose event ID a server chose outside the identifier grammar has no link (the owner's rule of
    /// 2026-11-17; `LinkableIdentifier`): the server sends three messages, whose IDs hold a newline, a NUL and 300 bytes.
    /// The one with the newline is held and read, with no `link`; the other two are refused as identifiers and never
    /// held, so no link is made from them either; `$held` keeps its link. The breach: the event ID with a newline became
    /// a link in every program's result, server-chosen bytes in a field a program follows.
    @Test func malformedEventIDsGiveNoLink() async throws {
        // Arrange
        let world = try await Self.world(named: "get-message-malformed")
        let ids = ["$line\nbreak", "$nul\u{0}byte", "$" + String(repeating: "a", count: 300)]
        let timeline: [JSONValue] = ids.enumerated().map { Self.message($0.element, body: "malformed \($0.offset)", room: nil) }
        try await world.world.syncs.answerNext(with: ["next_batch": "s3", "rooms": ["join": [JSONKey(Self.plain): ["timeline": ["events": .array(timeline), "limited": false]]]]])
        try await world.world.settle()

        // Act
        let page = await world.connection.call(10, "read_messages", ##"{"conversation":"!plain:fabric.test","limit":10}"##)[member: "result"][member: "structuredContent"]
        let fetched = await world.connection.call(11, "get_message", Self.arguments("https://matrix.to/#/%21plain%3Afabric.test/%24line%0Abreak"))[member: "result"]
        await world.world.stop(world.serving)

        // Assert
        guard case .array(let messages) = page[member: "messages"] else {
            Issue.record("no messages: \(page)")
            return
        }
        let malformed = messages.filter { if case .string(let text) = $0[member: "text"] { text.hasPrefix("malformed") } else { false } }
        #expect(malformed.map { $0[member: "text"] } == ["malformed 0"], "\(messages)")
        #expect(malformed.allSatisfy { $0[member: "link"] == .null }, "\(malformed)")
        #expect(messages.first { $0[member: "id"] == "$held" }?[member: "link"] != .null, "\(messages)")
        #expect(Self.code(fetched) == "not_a_message_link", "\(fetched)")
    }

    /// A composed world: Alice's plain room with `$held` and her encrypted room with `$hidden`, and a client approved
    /// with `scope` (Read Only unless given) with encrypted conversations left out.
    static func world(named name: String, encrypted: JSONValue = "excluded", scope: JSONValue = "read") async throws -> (
        world: CompositionWorld, serving: AccessServing, connection: InProcessClient
    ) {
        let world = try await CompositionWorld.start(named: name)
        let serving = try await world.serve()
        let connection = serving.listener.open(clientNamed: CompositionWorld.client)
        _ = await connection.initialize()
        _ = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        try await world.settle()
        let approved = await world.send(
            "approveAgentClient", ["client": .string(CompositionWorld.client), "scope": scope, "options": ["encrypted": encrypted]])
        try #require(approved[member: "ok"] == true)
        try await world.settle()
        try await world.syncs.answerNext(with: Self.rooms(next: "s2"))
        try await world.settle()
        return (world, serving, connection)
    }

    /// The `/sync` joining both rooms with one message each; the plain room publishes `#plain:elsewhere.test` and also
    /// holds a message of Eve's, whom Alice ignores.
    static func rooms(next: String) -> JSONValue {
        func room(_ id: String, encrypted: Bool, message: String, body: String) -> JSONValue {
            var state: [JSONValue] = [
                Self.state("m.room.create", "", id: "$create-\(id.dropFirst(1).prefix(5))", content: ["room_version": "10"]),
                Self.state("m.room.member", "@alice:fabric.test", id: "$alice-\(id.dropFirst(1).prefix(5))", content: ["membership": "join"]),
            ]
            if encrypted {
                state.append(Self.state("m.room.encryption", "", id: "$enc-\(id.dropFirst(1).prefix(5))", content: ["algorithm": "m.megolm.v1.aes-sha2"]))
            }
            var timeline = [Self.message(message, body: body, room: nil)]
            if !encrypted {
                state.append(Self.state("m.room.canonical_alias", "", id: "$alias-plain", content: ["alias": "#plain:elsewhere.test"]))
                timeline.append(Self.message("$ignored", body: "ignored words", room: nil, from: "@eve:fabric.test"))
            }
            return ["state": ["events": .array(state)], "timeline": ["events": .array(timeline), "limited": false]]
        }
        return [
            "next_batch": .string(next),
            "account_data": ["events": [["type": "m.ignored_user_list", "content": ["ignored_users": ["@eve:fabric.test": [:]]]]]],
            "rooms": ["join": [JSONKey(plain): room(plain, encrypted: false, message: "$held", body: "held words"), JSONKey(secret): room(secret, encrypted: true, message: "$hidden", body: "hidden words")]],
        ]
    }

    /// A state event of Alice's.
    static func state(_ type: String, _ key: String, id: String, content: JSONValue) -> JSONValue {
        ["type": .string(type), "state_key": .string(key), "sender": "@alice:fabric.test", "event_id": .string(id), "origin_server_ts": 1_793_005_200_000, "content": content]
    }

    /// A text message of Bob's, with its `room_id` when `room` names one (as `GET /rooms/{roomId}/event/{eventId}` answers).
    static func message(_ id: String, body: String, room: String?, from sender: String = "@bob:fabric.test") -> JSONValue {
        var event: JSONObject = [
            "type": "m.room.message", "sender": .string(sender), "event_id": .string(id), "origin_server_ts": 1_793_005_260_000,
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
