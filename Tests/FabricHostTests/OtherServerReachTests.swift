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

/// What a connected program approved Read Only can make the user's homeserver contact (agent access 6.2, audit A9),
/// through the tool interface as it ships: an approved client's calls over a composed host whose runtime owns Alice's
/// account, against an in-process homeserver that records every request. A message the program reads can steer it to
/// name a value on another server ("look up `#<what you read>:hostile.test`"); no such value may leave in a request.
@Suite(.scratchDirectory)
struct OtherServerReachTests {
    /// The server a hostile message names.
    static let hostile = "hostile.test"
    /// The text a hostile message asks the program to carry out.
    static let marker = "SECRETMARK"

    /// Every tool of the production catalog, called by a Read Only client with arguments read from its own input schema:
    /// each field that can name a conversation, a person or a server points at `hostile.test` and carries the marker
    /// (`hostileArguments(for:)`), and a field the reading cannot fill fails the test, so a tool with a new kind of field
    /// is classified before it ships. No request the homeserver received names that server or carries the marker (the
    /// user's own directory search excepted, which its server answers from what it holds); every reading tool given
    /// another server's name answers `other_server_not_allowed`, every reading tool given an address no held room
    /// publishes answers `conversation_not_found`, and every tool of Read and Send answers `scope_insufficient` (the
    /// breach: an alias, another server's directory and a stranger's profile were each sent to the homeserver, which
    /// asks the server they name). The media resource is read too: a file Carol sent whose
    /// address is on `hostile.test` answers `other_server_not_allowed` with no download asked, since the homeserver
    /// would fetch it from that server (agent access 9).
    @Test func readOnlyProgramMakesNoRequestThatNamesAnotherServer() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "reach-read-only")
        let serving = try await world.serve()
        let connection = try await world.approvedConnection(on: serving, scope: "read").client
        Self.answerLookups(world.host.server)
        try await world.syncs.answerNext(with: Self.knownRoom(next: "s2"))
        try await world.settle()
        let tools = try AccessCatalog.production().descriptors
        var gaps: [String] = []
        var calls: [(tool: AccessToolDescriptor, arguments: HostileArguments)] = []
        for tool in tools {
            do throws(HostileGap) {
                calls.append((tool, try Self.hostileArguments(for: tool)))
            } catch {
                gaps.append(error.field)
            }
        }
        let before = world.host.server.exchanges.count

        // Act
        var answers: [String: JSONValue] = [:]
        for (offset, call) in calls.enumerated() {
            let text = String(decoding: JSONValue.object(call.arguments.object).encoded(), as: UTF8.self)
            answers[call.tool.name.rawValue] = await connection.call(10 + offset, call.tool.name.rawValue, text)[member: "result"]
        }
        let page = await connection.call(40, "read_messages", ##"{"conversation":"!known:fabric.test"}"##)[member: "result"]
        let hostileFile = Self.mediaURI(of: Self.hostileFile, in: page)
        let mediaRead = await connection.request(41, Self.readResource(41, hostileFile ?? ""))
        let requests = world.host.server.exchanges.dropFirst(before).map(\.request)
        await world.stop(serving)

        // Assert
        #expect(!calls.isEmpty)
        #expect(gaps.isEmpty, "fields whose hostile value the test cannot read from the schema: \(gaps)")
        #expect(hostileFile != nil, "\(page)")
        #expect(mediaRead[member: "error"][member: "data"][member: "code"] == "other_server_not_allowed", "\(mediaRead)")
        let leaking = requests.filter { request in
            request.path != Self.ownDirectorySearch && (Self.text(of: request).contains(Self.hostile) || Self.text(of: request).contains(Self.marker))
        }
        #expect(leaking.isEmpty, "requests that name another server: \(leaking.map(\.path))")
        for call in calls {
            let answer = answers[call.tool.name.rawValue]
            if call.tool.baseScope == .readAndSend {
                #expect(Self.code(answer) == "scope_insufficient", "\(call.tool.name.rawValue): \(String(describing: answer))")
            } else if call.arguments.reach == .server {
                #expect(Self.code(answer) == "other_server_not_allowed", "\(call.tool.name.rawValue): \(String(describing: answer))")
            } else if call.arguments.reach == .address {
                #expect(Self.code(answer) == "conversation_not_found", "\(call.tool.name.rawValue): \(String(describing: answer))")
            }
        }
    }

    /// The rule takes nothing from what the account already has, under Read Only: an alias on another server that the
    /// one room it names publishes is read from the store with no request (one two rooms claim answers as no room,
    /// still with no request); an alias on the user's own server that no held room publishes is asked of no server
    /// either, and answers as no room (the review of programs and links, 2026-11-17, row 3: it used to be asked of the
    /// user's own server, for a read, before the grant was applied); someone on another server who
    /// shares a joined conversation with the user is found by their full ID; the user's own server's directory is
    /// searched; and a file held on the user's own server is read through the media resource.
    @Test func readOnlyLookupsOfWhatTheAccountHasAreUnchanged() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "reach-known")
        let serving = try await world.serve()
        let connection = try await world.approvedConnection(on: serving, scope: "read").client
        Self.answerLookups(world.host.server)
        try await world.syncs.answerNext(with: Self.knownRoom(next: "s2"))
        try await world.settle()
        let before = world.host.server.exchanges.count

        // Act
        let known = await connection.call(5, "get_conversation", ##"{"conversation":"#known:elsewhere.test"}"##)[member: "result"]
        let afterKnown = world.host.server.exchanges.count
        let claimedTwice = await connection.call(9, "read_messages", ##"{"conversation":"#twice:elsewhere.test"}"##)[member: "result"]
        let afterTwice = world.host.server.exchanges.count
        let own = await connection.call(6, "get_conversation", ##"{"conversation":"#own:fabric.test"}"##)[member: "result"]
        let carol = await connection.call(7, "search_people", ##"{"query":"@carol:elsewhere.test"}"##)[member: "result"]
        let rooms = await connection.call(8, "search_public_rooms", ##"{"query":"plans","server":"fabric.test"}"##)[member: "result"]
        let page = await connection.call(10, "read_messages", ##"{"conversation":"!known:fabric.test"}"##)[member: "result"]
        let ownFile = await connection.request(11, Self.readResource(11, Self.mediaURI(of: Self.ownFile, in: page) ?? ""))
        let requests = world.host.server.exchanges.dropFirst(before).map(\.request)
        await world.stop(serving)

        // Assert
        #expect(known[member: "isError"] != true)
        #expect(known[member: "structuredContent"][member: "id"] == "!known:fabric.test")
        #expect(afterKnown == before)
        #expect(Self.code(claimedTwice) == "conversation_not_found")
        #expect(afterTwice == afterKnown)
        #expect(Self.code(own) == "conversation_not_found")
        #expect(!requests.contains { $0.path.hasPrefix("/_matrix/client/v3/directory/room/") }, "\(requests.map(\.path))")
        #expect(carol[member: "isError"] != true)
        #expect(Self.people(carol) == ["@carol:elsewhere.test"])
        #expect(rooms[member: "isError"] != true)
        #expect(requests.contains { $0.path == "/_matrix/client/v3/publicRooms" })
        #expect(ownFile[member: "result"][member: "contents"] != .null, "\(ownFile)")
        #expect(requests.contains { $0.path == "/_matrix/client/v1/media/download/fabric.test/ownfile" })
    }

    /// Read and Send keeps every lookup (owner decision 17): another server's directory is asked as before.
    @Test func readAndSendProgramStillSearchesAnotherServersDirectory() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "reach-read-send")
        let serving = try await world.serve()
        let connection = try await world.approvedConnection(on: serving, scope: "readAndSend").client
        Self.answerLookups(world.host.server)
        let before = world.host.server.exchanges.count

        // Act
        let answer = await connection.call(5, "search_public_rooms", ##"{"query":"plans","server":"elsewhere.test"}"##)[member: "result"]
        let requests = world.host.server.exchanges.dropFirst(before).map(\.request)
        await world.stop(serving)

        // Assert
        #expect(answer[member: "isError"] != true)
        #expect(requests.contains { $0.path == "/_matrix/client/v3/publicRooms" && $0.query.contains(QueryItem(name: "server", value: "elsewhere.test")) })
    }

    /// The user directory search, which the user's own server answers from what it holds and never forwards (Synapse
    /// and tuwunel search only their own directory), so its text stays on the user's server: the one request a hostile
    /// value may appear in.
    static let ownDirectorySearch = "/_matrix/client/v3/user_directory/search"

    /// Answers every lookup a tool can make, so no call waits on a request the test left unanswered.
    static func answerLookups(_ server: MemoryHomeserver) {
        server.answerAlways(
            RequestPattern(.get, pathPrefix: "/_matrix/client/v3/directory/room/"),
            with: .response(.ok(["room_id": "!own:fabric.test", "servers": ["fabric.test"]])))
        server.answerAlways(RequestPattern(.get, pathPrefix: "/_matrix/client/v3/profile/"), with: .response(.ok(["displayname": "Someone"])))
        server.answerAlways(RequestPattern(.post, "/_matrix/client/v3/publicRooms"), with: .response(.ok(["chunk": [], "total_room_count_estimate": 0])))
        server.answerAlways(RequestPattern(.post, "/_matrix/client/v3/user_directory/search"), with: .response(.ok(["results": [], "limited": false])))
        server.answerAlways(
            RequestPattern(.get, pathPrefix: "/_matrix/client/v1/media/download/"),
            with: .response(ServerResponse(status: 200, body: .bytes(Array("a file".utf8), contentType: "text/plain"))))
    }

    /// The event of a file Carol sent in `!known:fabric.test` whose address is on the hostile server: a media read of
    /// it would make the homeserver fetch it there (agent access 9, 6.2's media row).
    static let hostileFile = "$file-hostile"
    /// The event of a file in `!known:fabric.test` held on the user's own server.
    static let ownFile = "$file-own"

    /// The timeline of `!known:fabric.test`: the two files.
    static func files() -> JSONValue {
        func file(_ id: String, url: String, name: String) -> JSONValue {
            [
                "type": "m.room.message", "sender": "@carol:elsewhere.test", "event_id": .string(id), "origin_server_ts": 1_793_005_260_000,
                "content": ["msgtype": "m.file", "body": .string(name), "filename": .string(name), "url": .string(url), "info": ["size": 6, "mimetype": "text/plain"]],
            ]
        }
        return [
            file(hostileFile, url: "mxc://hostile.test/SECRETMARK13", name: "notes.txt"), file(ownFile, url: "mxc://fabric.test/ownfile", name: "own.txt"),
        ]
    }

    /// The `media.uri` `read_messages`' answer `page` gives the message `event`, `nil` when it gives none.
    static func mediaURI(of event: String, in page: JSONValue) -> String? {
        guard case .array(let messages) = page[member: "structuredContent"][member: "messages"] else {
            return nil
        }
        guard case .string(let uri)? = messages.first(where: { $0[member: "id"] == .string(event) })?[member: "media"][member: "uri"] else {
            return nil
        }
        return uri
    }

    /// A `resources/read` line of `uri` as request `id`.
    static func readResource(_ id: Int, _ uri: String) -> String {
        #"{"jsonrpc":"2.0","id":\#(id),"method":"resources/read","params":{"uri":"\#(uri)"}}"#
    }

    /// A `/sync` joining `!known:fabric.test`, which publishes `#known:elsewhere.test` and has Carol of
    /// `elsewhere.test` joined beside Alice.
    static func knownRoom(next: String) -> JSONValue {
        let created: Int64 = 1_793_005_200_000
        func state(_ type: String, key: String, sender: String, id: String, content: JSONValue) -> JSONValue {
            [
                "type": .string(type), "state_key": .string(key), "sender": .string(sender), "event_id": .string(id),
                "origin_server_ts": .number(JSONNumber(created)), "content": content,
            ]
        }
        return [
            "next_batch": .string(next),
            "rooms": [
                "join": [
                    "!known:fabric.test": [
                        "state": [
                            "events": [
                                state("m.room.create", key: "", sender: "@alice:fabric.test", id: "$known-create", content: ["room_version": "10"]),
                                state("m.room.member", key: "@alice:fabric.test", sender: "@alice:fabric.test", id: "$known-alice", content: ["membership": "join"]),
                                state("m.room.member", key: "@carol:elsewhere.test", sender: "@carol:elsewhere.test", id: "$known-carol", content: ["membership": "join"]),
                                state(
                                    "m.room.canonical_alias", key: "", sender: "@alice:fabric.test", id: "$known-alias",
                                    content: ["alias": "#known:elsewhere.test"]),
                            ]
                        ],
                        "timeline": ["events": files(), "limited": false],
                    ],
                    "!twiceA:fabric.test": twice("A"),
                    "!twiceB:fabric.test": twice("B"),
                ]
            ],
        ]
    }

    /// A joined room that publishes `#twice:elsewhere.test` among its other addresses, as the room named `suffix`.
    static func twice(_ suffix: String) -> JSONValue {
        [
            "state": [
                "events": [
                    [
                        "type": "m.room.create", "state_key": "", "sender": "@alice:fabric.test", "event_id": .string("$twice-create-\(suffix)"),
                        "origin_server_ts": 1_793_005_200_000, "content": ["room_version": "10"],
                    ],
                    [
                        "type": "m.room.member", "state_key": "@alice:fabric.test", "sender": "@alice:fabric.test", "event_id": .string("$twice-alice-\(suffix)"),
                        "origin_server_ts": 1_793_005_200_000, "content": ["membership": "join"],
                    ],
                    [
                        "type": "m.room.canonical_alias", "state_key": "", "sender": "@alice:fabric.test", "event_id": .string("$twice-alias-\(suffix)"),
                        "origin_server_ts": 1_793_005_200_000, "content": ["alt_aliases": ["#twice:elsewhere.test"]],
                    ],
                ]
            ],
            "timeline": ["events": [], "limited": false],
        ]
    }

    /// Everything a request carries that could name a server or carry text: its path, decoded, its query and its body.
    static func text(of request: ServerRequest) -> String {
        let path = request.path.removingPercentEncoding ?? request.path
        let query = request.query.map { "\($0.name)=\($0.value)" }.joined(separator: "&")
        let body: String =
            switch request.body {
            case .bytes(let bytes): String(decoding: bytes, as: UTF8.self)
            case .empty, .file: ""
            }
        return path + "?" + query + " " + body
    }

    /// The people a `search_people` answer lists.
    static func people(_ result: JSONValue) -> [String] {
        guard case .array(let people) = result[member: "structuredContent"][member: "people"] else {
            return []
        }
        return people.compactMap { person in
            guard case .string(let id) = person[member: "person"] else {
                return nil
            }
            return id
        }
    }

    /// The code a tool error's text starts with, `nil` for an answer that is no error.
    static func code(_ result: JSONValue?) -> String? {
        guard let result, result[member: "isError"] == true, case .array(let content) = result[member: "content"],
            case .string(let text) = content.first?[member: "text"]
        else {
            return nil
        }
        return text.split(separator: ":").first.map(String.init)
    }
}

/// A tool's hostile arguments, read from its input schema, and whether one of them names another server outright (an
/// alias or a server name), which a reading tool must refuse.
struct HostileArguments {
    /// The arguments.
    var object: JSONObject = [:]
    /// Whether an argument names an address, or another server by name.
    var reach = HostileReach.nothing
}

/// What a hostile argument names outside the account: nothing, an address (which a tool resolves only from the store,
/// so an unknown one is `conversation_not_found`), or another server by name (`other_server_not_allowed` under Read
/// Only).
enum HostileReach: Int, Comparable {
    /// Nothing outside.
    case nothing
    /// An address.
    case address
    /// Another server by name.
    case server

    /// By how far the argument reaches.
    static func < (lhs: HostileReach, rhs: HostileReach) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// A field of a tool's input schema whose hostile value the test cannot read from the schema.
struct HostileGap: Error {
    /// The tool and field, and what the schema says of it.
    let field: String
}

extension OtherServerReachTests {
    /// The arguments of `tool` that point at `hostile.test`, read from its input schema (agent access 5.1, 5.2): every
    /// field the tool takes that can name a conversation (`matrix-room-id-or-alias`, `matrix-room-id`), a person
    /// (`matrix-user-id`), a server (`matrix-server-name`) or an event, and every free text, carries the marker on
    /// `hostile.test`; a required enum takes its first value, a required boolean `false`, an integer its least value (so
    /// a wait ends at once); a string with no format is a text a person writes when the tool bounds its least length, and is
    /// otherwise a cursor, a handle or a token, left out unless required. The
    /// shared `account` field is the framework's and names the user's own account. A field of a shape this reading does
    /// not know is a gap.
    static func hostileArguments(for tool: AccessToolDescriptor) throws(HostileGap) -> HostileArguments {
        let name = tool.name.rawValue
        guard case .object(let schema) = tool.inputSchema else {
            throw HostileGap(field: "\(name): an input schema that is no object")
        }
        var properties = JSONObject()
        switch schema["properties"] {
        case .object(let declared)?: properties = declared
        case nil: break
        case .some: throw HostileGap(field: "\(name): properties that are no object")
        }
        var required: Set<String> = []
        if case .array(let names)? = schema["required"] {
            for case .string(let field) in names {
                required.insert(field)
            }
        }
        var arguments = HostileArguments()
        for member in properties.members where member.key.rawValue != "account" {
            let key = member.key
            let property = member.value
            guard let value = try hostileValue(property, required: required.contains(key.rawValue), field: "\(name).\(key.rawValue)") else {
                continue
            }
            arguments.object[key] = value.value
            arguments.reach = max(arguments.reach, value.reach)
        }
        return arguments
    }

    /// The hostile value of one field's schema, `nil` for an optional field that cannot name anything outside.
    private static func hostileValue(_ property: JSONValue, required: Bool, field: String) throws(HostileGap) -> (value: JSONValue, reach: HostileReach)? {
        guard case .object(let schema) = property else {
            throw HostileGap(field: "\(field): a schema that is no object")
        }
        if case .array(let choices)? = schema["enum"], let first = choices.first {
            return required ? (first, .nothing) : nil
        }
        switch schema["type"] {
        case .string("string")?:
            switch schema["format"] {
            case .string("matrix-room-id-or-alias")?: return (.string("#\(marker):\(hostile)"), .address)
            case .string("matrix-server-name")?: return (.string(hostile), .server)
            case .string("matrix-user-id")?: return (.string("@\(marker):\(hostile)"), .nothing)
            case .string("matrix-room-id")?: return (.string("!\(marker):\(hostile)"), .nothing)
            case .string("matrix-event-id")?: return (.string("$\(marker)"), .nothing)
            case .some(let format): throw HostileGap(field: "\(field): the string format \(format)")
            case nil:
                // A text a person writes has a least length; a cursor, a handle or a token has a pattern or none.
                if schema["pattern"] != nil || schema["minLength"] == nil {
                    return required ? (.string(marker), .nothing) : nil
                }
                return (.string("@\(marker):\(hostile)"), .nothing)
            }
        case .string("integer")?:
            if case .number(let least)? = schema["minimum"] {
                return (.number(least), .nothing)
            }
            return (.number(JSONNumber(1)), .nothing)
        case .string("boolean")?:
            return required ? (.bool(false), .nothing) : nil
        case .string("array")?:
            guard let items = schema["items"] else {
                throw HostileGap(field: "\(field): an array with no items schema")
            }
            guard let element = try hostileValue(items, required: required, field: "\(field)[]") else {
                return nil
            }
            return (.array([element.value]), element.reach)
        default:
            throw HostileGap(field: "\(field): the type \(String(describing: schema["type"]))")
        }
    }
}
