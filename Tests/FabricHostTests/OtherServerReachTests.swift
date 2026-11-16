import FabricAPI
import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricJSON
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

    /// Every tool of the production catalog, called by a Read Only client with each argument that can name a server
    /// pointing at `hostile.test` and carrying the marker: no request the homeserver received names that server or
    /// carries the marker, and every lookup that would have reached it answers `other_server_not_allowed`. A tool the
    /// table below does not name fails the test, so a new tool gets a row (the breach: an alias, another server's
    /// directory and a stranger's profile were each sent to the homeserver, which asks the server they name). The media
    /// resource is read too: a file Carol sent whose address is on `hostile.test` answers `other_server_not_allowed`
    /// with no download asked, since the homeserver would fetch it from that server (agent access 9).
    @Test func readOnlyProgramMakesNoRequestThatNamesAnotherServer() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "reach-read-only")
        let serving = try await world.serve()
        let connection = try await world.approvedConnection(on: serving, scope: "read").client
        Self.answerLookups(world.host.server)
        try await world.syncs.answerNext(with: Self.knownRoom(next: "s2"))
        try await world.settle()
        let catalogTools = try AccessCatalog.production().descriptors.map(\.name.rawValue)
        let before = world.host.server.exchanges.count

        // Act
        var answers: [String: JSONValue] = [:]
        for (offset, tool) in catalogTools.enumerated() {
            guard let arguments = Self.hostileArguments[tool] else {
                continue
            }
            answers[tool] = await connection.call(10 + offset, tool, arguments)[member: "result"]
        }
        let page = await connection.call(40, "read_messages", ##"{"conversation":"!known:fabric.test"}"##)[member: "result"]
        let hostileFile = Self.mediaURI(of: Self.hostileFile, in: page)
        let mediaRead = await connection.request(41, Self.readResource(41, hostileFile ?? ""))
        let requests = world.host.server.exchanges.dropFirst(before).map(\.request)
        await world.stop(serving)

        // Assert
        #expect(hostileFile != nil, "\(page)")
        #expect(mediaRead[member: "error"][member: "data"][member: "code"] == "other_server_not_allowed", "\(mediaRead)")
        #expect(Set(catalogTools).subtracting(Self.hostileArguments.keys).isEmpty, "a tool has no row of hostile arguments")
        let leaking = requests.filter { request in
            request.path != Self.ownDirectorySearch && (Self.text(of: request).contains(Self.hostile) || Self.text(of: request).contains(Self.marker))
        }
        #expect(leaking.isEmpty, "requests that name another server: \(leaking.map(\.path))")
        for tool in ["get_conversation", "read_messages", "search_people", "search_public_rooms"] {
            #expect(Self.code(answers[tool]) == "other_server_not_allowed", "\(tool): \(String(describing: answers[tool]))")
        }
        for tool in ["send_message", "message_person", "join_conversation", "respond_to_invite", "rename_conversation", "set_display_name"] {
            #expect(Self.code(answers[tool]) == "scope_insufficient", "\(tool): \(String(describing: answers[tool]))")
        }
    }

    /// The rule takes nothing from what the account already has, under Read Only: an alias on another server that the
    /// one room it names publishes is read from the store with no request (one two rooms claim is refused, still with
    /// no request); an alias on the user's own server is asked of the user's own server; someone on another server who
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
        #expect(Self.code(claimedTwice) == "other_server_not_allowed")
        #expect(afterTwice == afterKnown)
        #expect(Self.code(own) != "other_server_not_allowed")
        #expect(requests.contains { $0.path == "/_matrix/client/v3/directory/room/%23own%3Afabric.test" })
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

    /// Each production tool's arguments, every one that can name a server pointing at `hostile.test` with the marker.
    static let hostileArguments: [String: String] = [
        "list_accounts": "{}",
        "list_conversations": ##"{"query":"SECRETMARK hostile.test"}"##,
        "get_conversation": ##"{"conversation":"#SECRETMARK1:hostile.test"}"##,
        "read_messages": ##"{"conversation":"#SECRETMARK2:hostile.test"}"##,
        "wait_for_events": ##"{"timeout_seconds":0,"from_people":["@SECRETMARK3:hostile.test"]}"##,
        "search_people": ##"{"query":"@SECRETMARK4:hostile.test"}"##,
        "search_public_rooms": ##"{"query":"SECRETMARK5","server":"hostile.test"}"##,
        "get_my_profile": "{}",
        "get_operation": ##"{"operation":"SECRETMARK6"}"##,
        "send_message": ##"{"conversation":"#SECRETMARK7:hostile.test","markdown":"SECRETMARK"}"##,
        "message_person": ##"{"person":"@SECRETMARK8:hostile.test","markdown":"SECRETMARK"}"##,
        "join_conversation": ##"{"conversation":"#SECRETMARK9:hostile.test","via":["hostile.test"]}"##,
        "respond_to_invite": ##"{"conversation":"#SECRETMARK10:hostile.test","response":"accept"}"##,
        "rename_conversation": ##"{"conversation":"#SECRETMARK11:hostile.test","name":"SECRETMARK"}"##,
        "set_display_name": ##"{"display_name":"SECRETMARK hostile.test"}"##,
        "cancel_operation": ##"{"operation":"SECRETMARK12"}"##,
    ]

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
