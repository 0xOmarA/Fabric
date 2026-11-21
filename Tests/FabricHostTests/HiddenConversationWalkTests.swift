import FabricAPI
import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricRuntime
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// What a connected program whose grant leaves encrypted conversations out learns through a conversation it may not see
/// (agent access 4.10), and where its requests may go (6.2): nothing, and nowhere outside. Every tool of the production
/// catalog is called, by a client of each scope, with arguments read from its own input schema (`ToolArgumentWalk`, the
/// reading `OtherServerReachTests` uses), once with every field and once with the required ones only, and with four
/// sets of values: three that point at a person (on the user's own server, then on another), a conversation, a message
/// (by ID, and by link as a text) and a file that exist only in an encrypted conversation of Alice's, and the hostile
/// ones that point at `hostile.test`.
/// A request nothing scripts is answered 404 alike in both worlds, so none waits for ever. Every answer must be identical
/// to the answer in a world where that conversation does not exist at all (names, counts, presence, order, `contact`
/// marks and errors alike; timing, operation IDs and cursors are not compared), and so must the requests that name
/// `hostile.test` or carry its marker; at Read none may, the user's own directory search excepted (Read and Send keeps
/// every lookup, owner decision 17, as `OtherServerReachTests` shows). A field the reading cannot fill fails the test; a
/// new tool is walked by being in the catalog.
@Suite(.scratchDirectory)
struct HiddenConversationWalkTests {
    /// The encrypted conversation.
    static let hidden = "!hidden:fabric.test"
    /// A member of it on the user's own server, in no other conversation.
    static let dana = "@dana:fabric.test"
    /// A member of it on another server, in no other conversation: a Read Only program may not look her up there, since
    /// the only conversation she shares with the user is one the grant hides (agent access 6.2, 4.10).
    static let erin = "@erin:elsewhere.test"
    /// A message Dana sent there.
    static let hiddenMessage = "$hidden-message"
    /// A file Dana sent there.
    static let hiddenFile = "$hidden-file"
    /// The name Dana and the conversation carry, which a search text names.
    static let name = "Danamark"
    /// The values that point at the hidden conversation's things.
    static let hiddenValues = WalkValues(
        conversation: .string(hidden), roomID: .string(hidden), person: .string(dana), event: .string(hiddenMessage), server: "fabric.test",
        text: .string(name), token: .string(hiddenMessage), namesAServer: false)
    /// `hiddenValues` with Erin as the person.
    static let erinValues = WalkValues(
        conversation: .string(hidden), roomID: .string(hidden), person: .string(erin), event: .string(hiddenMessage), server: "fabric.test",
        text: .string(erin), token: .string(hiddenMessage), namesAServer: false)
    /// `hiddenValues` with a link to the hidden message as the text (`get_message` opens a message by its link).
    static let linkValues = WalkValues(
        conversation: .string(hidden), roomID: .string(hidden), person: .string(dana), event: .string(hiddenMessage), server: "fabric.test",
        text: .string("https://matrix.to/#/\(hidden)/\(hiddenMessage)"), token: .string(hiddenMessage), namesAServer: false)
    /// The values that point at another server.
    static let hostileValues = WalkValues.hostile(OtherServerReachTests.hostile, marker: OtherServerReachTests.marker)

    /// The walk, at Read and at Read and Send.
    @Test(arguments: ["read", "readAndSend"])
    func aHiddenConversationChangesNoAnswerAndNoRequestLeavesTheServer(scope: String) async throws {
        // Arrange
        let tools = try AccessCatalog.production().descriptors
        var gaps: [String] = []
        var calls: [(name: String, arguments: String)] = []
        for tool in tools {
            for values in [Self.hiddenValues, Self.erinValues, Self.linkValues, Self.hostileValues] {
                for fullness in [WalkFullness.every, .required] {
                    do throws(HostileGap) {
                        calls.append((tool.name.rawValue, try ToolArgumentWalk.arguments(for: tool, values: values, fullness: fullness).text))
                    } catch {
                        gaps.append(error.field)
                    }
                }
            }
        }

        // Act
        let withHidden = try await Self.answers(to: calls, scope: scope, hidden: true)
        let without = try await Self.answers(to: calls, scope: scope, hidden: false)

        // Assert
        #expect(!calls.isEmpty)
        #expect(gaps.isEmpty, "fields the walk cannot fill from the schema: \(Set(gaps).sorted())")
        #expect(withHidden.answers.count == without.answers.count)
        for (index, call) in calls.enumerated() where index < withHidden.answers.count && index < without.answers.count {
            #expect(
                withHidden.answers[index] == without.answers[index],
                "\(scope) \(call.name) \(call.arguments)\n  with the hidden conversation: \(withHidden.answers[index])\n  without it:                   \(without.answers[index])")
        }
        #expect(
            withHidden.leaking == without.leaking,
            "requests that name another server, with the hidden conversation: \(withHidden.leaking), without it: \(without.leaking)")
        if scope == "read" {
            #expect(withHidden.leaking.isEmpty, "requests that name another server, with the hidden conversation: \(withHidden.leaking)")
        }
    }

    /// An operation-like substring in the sealed cursor does not change the compared wait answer.
    @Test(arguments: ["e1.Exampleop-Remainder", "e1.Exampleop_Remainder"])
    func anOperationLikeSubstringDoesNotChangeANormalisedEventCursor(_ cursor: String) {
        // Arrange
        let answer: JSONValue = [
            "content": [["type": "text", "text": .string(#"{"events":[],"cursor":"\#(cursor)","outcome":"timeout","applied_timeout_seconds":0}"#)]],
            "structuredContent": ["events": [], "cursor": .string(cursor), "outcome": "timeout", "applied_timeout_seconds": 0],
        ]
        // Act
        let actual = Self.normalised(answer)

        // Assert
        let expected = String(decoding: answer.encoded(), as: UTF8.self).replacingOccurrences(of: cursor, with: "e1.*")
        #expect(actual == expected)
    }

    /// What one world answered: the normalised answers to the calls and to `resources/list`, and the paths of the
    /// requests the calls made that name another server.
    struct WorldAnswers {
        /// The answers.
        let answers: [String]
        /// The requests that name `hostile.test` or carry the marker.
        let leaking: [String]
    }

    /// The normalised answers to `calls`, then to `resources/list`, in a world with or without the hidden conversation,
    /// and the requests that left for another server.
    static func answers(to calls: [(name: String, arguments: String)], scope: String, hidden: Bool) async throws -> WorldAnswers {
        let world = try await CompositionWorld.start(named: "hidden-walk-\(scope)-\(hidden)")
        let serving = try await world.serve()
        let connection = serving.listener.open(clientNamed: CompositionWorld.client)
        _ = await connection.initialize()
        _ = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        try await world.settle()
        let approved = await world.send(
            "approveAgentClient", ["client": .string(CompositionWorld.client), "scope": .string(scope), "options": ["encrypted": "excluded"]])
        try #require(approved[member: "ok"] == true, "\(approved)")
        try await world.settle()
        Self.answerEverything(world.host.server)
        Self.answerTheRest(world.host.server)
        try await world.syncs.answerNext(with: Self.sync(hidden: hidden))
        try await world.settle()
        let before = world.host.server.exchanges.count
        var answers: [String] = []
        for (offset, call) in calls.enumerated() {
            let answer = await connection.call(10 + offset, call.name, call.arguments)
            try await world.settle()
            answers.append(Self.normalised(answer[member: "result"]))
        }
        let resources = await connection.request(9_000, #"{"jsonrpc":"2.0","id":9000,"method":"resources/list","params":{}}"#)
        answers.append(Self.normalised(resources[member: "result"]))
        let leaking = world.host.server.exchanges.dropFirst(before).map(\.request).filter { request in
            let text = OtherServerReachTests.text(of: request)
            return request.path != OtherServerReachTests.ownDirectorySearch
                && (text.contains(OtherServerReachTests.hostile) || text.contains(OtherServerReachTests.marker))
        }.map(\.path)
        await world.stop(serving)
        return WorldAnswers(answers: answers, leaking: leaking)
    }

    /// An answer as text, with what differs between two runs of the same world for reasons of its own (an operation's
    /// generated ID, an opaque cursor or handle) replaced by its kind, so only what the worlds hold can differ.
    static func normalised(_ answer: JSONValue) -> String {
        var text = String(decoding: answer.encoded(), as: UTF8.self)
        // A sealed cursor's base64url text can contain an operation-like substring, so replace it first.
        let opaque = [(#"e1\.[A-Za-z0-9_-]+"#, "e1.*"), (#"op[-_][A-Za-z0-9_-]+"#, "op-*"), (#""[A-Za-z0-9_-]{24,}""#, "\"<opaque>\"")]
        for (pattern, replacement) in opaque {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return text
    }

    /// Answers every request a tool can make that the world does not script: lookups as an empty or unknown answer,
    /// writes as refused, so no call waits on a request the test left unanswered and both worlds answer alike.
    static func answerEverything(_ server: MemoryHomeserver) {
        let forbidden = ServerOutcome.response(.matrixError(status: 403, errcode: "M_FORBIDDEN", message: "not allowed"))
        server.answerAlways(
            RequestPattern(.get, pathPrefix: "/_matrix/client/v3/directory/room/"),
            with: .response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "no such alias")))
        server.answerAlways(RequestPattern(.get, pathPrefix: "/_matrix/client/v3/profile/"), with: .response(.ok(["displayname": .string(name)])))
        server.answerAlways(RequestPattern(.post, "/_matrix/client/v3/publicRooms"), with: .response(.ok(["chunk": [], "total_room_count_estimate": 0])))
        server.answerAlways(RequestPattern(.post, "/_matrix/client/v3/user_directory/search"), with: .response(.ok(["results": [], "limited": false])))
        server.answerAlways(RequestPattern(.get, pathPrefix: "/_matrix/client/v1/media/download/"), with: forbidden)
        server.answerAlways(RequestPattern(.get, pathPrefix: "/_matrix/client/v1/summary/"), with: forbidden)
        server.answerAlways(RequestPattern(.get, pathPrefix: "/_matrix/client/unstable/im.nheko.summary/"), with: forbidden)
        server.answerAlways(RequestPattern(.post, pathPrefix: "/_matrix/client/v3/join/"), with: forbidden)
        server.answerAlways(RequestPattern(.post, pathPrefix: "/_matrix/client/v3/createRoom"), with: forbidden)
        server.answerAlways(RequestPattern(.put, pathPrefix: "/_matrix/client/v3/profile/"), with: forbidden)
        server.answerAlways(RequestPattern(.put, pathPrefix: "/_matrix/client/v3/rooms/"), with: forbidden)
        server.answerAlways(RequestPattern(.post, pathPrefix: "/_matrix/client/v3/rooms/"), with: forbidden)
        server.answerAlways(RequestPattern(.get, pathPrefix: "/_matrix/client/v3/rooms/"), with: forbidden)
    }

    /// Answers 404 to every request nothing else answers (the world's own routes and the answers above are asked
    /// first), the long-poll `/sync` excepted, so no call waits for ever on a request this test did not foresee, and
    /// both worlds answer it alike.
    static func answerTheRest(_ server: MemoryHomeserver) {
        let unscripted = ServerOutcome.response(.matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "not scripted"))
        let respond: @Sendable (ServerRequest, inout RouteContext) -> RouteReply = { request, _ in
            request.path.hasPrefix("/_matrix/client/v3/sync") ? .pass : .answer(unscripted)
        }
        server.addRoute(MemoryRoute("test.unscripted", serving: RequestPattern(.get, pathPrefix: "/_matrix/"), respond: respond))
        server.addRoute(MemoryRoute("test.unscripted", serving: RequestPattern(.post, pathPrefix: "/_matrix/"), respond: respond))
        server.addRoute(MemoryRoute("test.unscripted", serving: RequestPattern(.put, pathPrefix: "/_matrix/"), respond: respond))
        server.addRoute(MemoryRoute("test.unscripted", serving: RequestPattern(.delete, pathPrefix: "/_matrix/"), respond: respond))
    }

    /// The `/sync` of either world: `!known` (unencrypted, Alice and Bob, a message of Bob's); with `hidden`, also
    /// `!hidden` (encrypted, named like Dana, Alice, Dana and Erin, a message and a file of Dana's, unread and
    /// highlighted).
    static func sync(hidden: Bool) -> JSONValue {
        var join: JSONObject = [
            "!known:fabric.test": room(
                "known", members: [("@bob:fabric.test", "Bob")], encrypted: false, name: "Known",
                events: [message("$known-message", sender: "@bob:fabric.test", body: "hello")])
        ]
        if hidden {
            join[JSONKey(Self.hidden)] = room(
                "hidden", members: [(dana, name), (erin, "Erin")], encrypted: true, name: name,
                events: [message(hiddenMessage, sender: dana, body: "\(name) plans"), file(hiddenFile, sender: dana)],
                unread: ["notification_count": 2, "highlight_count": 1])
        }
        return ["next_batch": "s2", "rooms": ["join": .object(join)]]
    }

    /// A joined room's section.
    static func room(
        _ id: String, members: [(user: String, name: String)], encrypted: Bool, name: String, events: [JSONValue],
        unread: JSONValue = ["notification_count": 0, "highlight_count": 0]
    ) -> JSONValue {
        func state(_ type: String, _ key: String, sender: String, _ content: JSONValue, _ suffix: String) -> JSONValue {
            [
                "type": .string(type), "state_key": .string(key), "sender": .string(sender), "event_id": .string("$\(id)-\(suffix)"),
                "origin_server_ts": 1_793_005_200_000, "content": content,
            ]
        }
        var stateEvents: [JSONValue] = [
            state("m.room.create", "", sender: "@alice:fabric.test", ["room_version": "10"], "create"),
            state("m.room.member", "@alice:fabric.test", sender: "@alice:fabric.test", ["membership": "join"], "alice"),
            state("m.room.name", "", sender: "@alice:fabric.test", ["name": .string(name)], "name"),
        ]
        for (index, member) in members.enumerated() {
            stateEvents.append(state("m.room.member", member.user, sender: member.user, ["membership": "join", "displayname": .string(member.name)], "member\(index)"))
        }
        if encrypted {
            stateEvents.append(state("m.room.encryption", "", sender: "@alice:fabric.test", ["algorithm": "m.megolm.v1.aes-sha2"], "encryption"))
        }
        return [
            "state": ["events": .array(stateEvents)], "timeline": ["events": .array(events), "limited": false], "unread_notifications": unread,
            "summary": ["m.joined_member_count": .number(JSONNumber(Int64(members.count + 1))), "m.invited_member_count": 0],
        ]
    }

    /// A text message.
    static func message(_ id: String, sender: String, body: String) -> JSONValue {
        ["type": "m.room.message", "sender": .string(sender), "event_id": .string(id), "origin_server_ts": 1_793_005_260_000, "content": ["msgtype": "m.text", "body": .string(body)]]
    }

    /// A file message.
    static func file(_ id: String, sender: String) -> JSONValue {
        [
            "type": "m.room.message", "sender": .string(sender), "event_id": .string(id), "origin_server_ts": 1_793_005_270_000,
            "content": ["msgtype": "m.file", "body": "notes.txt", "filename": "notes.txt", "url": "mxc://fabric.test/hiddenfile", "info": ["size": 6, "mimetype": "text/plain"]],
        ]
    }
}
