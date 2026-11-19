import FabricAPI
import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// The review of programs and links (2026-11-17), rows 3 to 7, as they ship: an approved Read and Send client over a
/// composed host whose runtime owns Alice's account, against an in-process homeserver that records every request.
/// Alice's plain room publishes `#plain:elsewhere.test`. A conversation given by address resolves only from the
/// addresses the store's rooms publish, for every tool; a join or a first message to someone new asks the person first
/// and sends nothing before the Allow: the address reaches the server only in the join itself, and the person's profile
/// only in the creation.
@Suite(.scratchDirectory)
struct ResolveFromTheStoreCompositionTests {
    /// An address no held room publishes, on another server and on Alice's own, answers `conversation_not_found` word for
    /// word as a room ID nobody has, in a read, a description, a send and a rename, and no request leaves for any of them;
    /// the held room's address reads its messages. The breach (rows 3 to 5): each looked the address up on Alice's
    /// server, which asks the address's server, before the grant was applied, and a Read and Send client could make it do
    /// so 600 times a minute.
    @Test func addressesResolveOnlyFromTheStoreForReadsAndPlans() async throws {
        // Arrange
        let world = try await GetMessageCompositionTests.world(named: "resolve-store", scope: "readAndSend")
        let server = world.world.host.server
        Self.answerLookups(server)
        let before = server.exchanges.count
        let calls: [(String, String)] = [
            ("read_messages", #"{"conversation":"%@"}"#), ("get_conversation", #"{"conversation":"%@"}"#),
            ("send_message", #"{"conversation":"%@","markdown":"hello"}"#), ("rename_conversation", #"{"conversation":"%@","name":"New name"}"#),
        ]

        // Act
        var answers: [String: [String: JSONValue]] = [:]
        var id = 10
        for (tool, template) in calls {
            for target in ["#unheard:other.example", "#unheard:fabric.test", "!nowhere:example.org"] {
                id += 1
                answers[tool, default: [:]][target] = await world.connection.call(id, tool, template.replacingOccurrences(of: "%@", with: target))[member: "result"]
            }
        }
        let held = await world.connection.call(40, "read_messages", ##"{"conversation":"#plain:elsewhere.test","limit":1}"##)[member: "result"]
        let requests = Self.paths(server, after: before)
        await world.world.stop(world.serving)

        // Assert
        for (tool, _) in calls {
            let byTarget = answers[tool] ?? [:]
            #expect(GetMessageCompositionTests.code(byTarget["!nowhere:example.org"] ?? .null) == "conversation_not_found", "\(tool): \(byTarget)")
            #expect(byTarget["#unheard:other.example"]?[member: "content"] == byTarget["!nowhere:example.org"]?[member: "content"], "\(tool): \(byTarget)")
            #expect(byTarget["#unheard:fabric.test"]?[member: "content"] == byTarget["!nowhere:example.org"]?[member: "content"], "\(tool): \(byTarget)")
        }
        #expect(held[member: "isError"] != true, "\(held)")
        #expect(requests.isEmpty, "\(requests)")
    }

    /// `join_conversation` with an address no held room publishes stores the joining step and sends nothing: no look-up,
    /// no preview, no join. The step names the address as the program gave it and says Fabric has not looked it up.
    /// Once Alice allows it, the address goes to her server in the join itself (`POST /join/{roomAlias}`) and in no
    /// other request. The breach (row 6): the plan looked the address up first, so its server heard of it before Alice
    /// was asked, and heard of it even when she said no.
    @Test func aJoinByAnUnknownAddressAsksFirstAndSendsTheAddressOnlyInTheJoin() async throws {
        // Arrange
        let world = try await GetMessageCompositionTests.world(named: "resolve-join", scope: "readAndSend")
        let server = world.world.host.server
        Self.answerLookups(server)
        let join = RequestPattern(.post, "/_matrix/client/v3/join/%23new%3Aother.example")
        server.answerAlways(join, with: .response(.ok(["room_id": "!new:other.example"])))
        let before = server.exchanges.count

        // Act
        let call = await world.connection.call(10, "join_conversation", ##"{"conversation":"#new:other.example","wait_seconds":0}"##)[member: "result"]
        try await world.world.settle()
        let beforeAllow = Self.paths(server, after: before)
        let steps = await world.world.send("probe", ["probe": "accessSteps", "account": .string(world.world.account.rawValue)])
        let step = Self.elements(steps[member: "result"][member: "steps"]).first ?? .null
        let allowed = await world.world.send(
            "answerAgentStep", ["step": step[member: "step"], "account": .string(world.world.account.rawValue), "allow": true])
        try await world.world.settle()
        let afterAllow = Self.paths(server, after: before)
        await world.world.stop(world.serving)

        // Assert
        #expect(call[member: "isError"] != true, "\(call)")
        #expect(beforeAllow.isEmpty, "\(beforeAllow)")
        #expect(step[member: "kind"] == "joining", "\(steps)")
        #expect(step[member: "prepared"][member: "kind"] == "sync.joinAddress", "\(step)")
        #expect(String(describing: step[member: "body"]).contains("has not looked the address up"), "\(step)")
        #expect(allowed[member: "ok"] == true, "\(allowed)")
        #expect(afterAllow.contains("/_matrix/client/v3/join/%23new%3Aother.example"), "\(afterAllow)")
        #expect(!afterAllow.contains { $0.contains("/directory/room/") || $0.contains("/summary") || $0.contains("/hierarchy") }, "\(afterAllow)")
    }

    /// `message_person` to someone Alice shares nothing with stores the first-contact step and sends nothing, no profile
    /// read included; once she allows it, the creation reads the person's profile first, and a server that says they do
    /// not exist ends the operation `person_not_found` before any room is made. The breach (row 7): the plan read the
    /// profile before Alice was asked, so the person's server heard of the program's choice even when she said no. The
    /// server answers the creation step's own check first (the joined rooms and their create events, none of them this
    /// creation's), which it makes before it creates.
    @Test func aFirstMessageToSomeoneNewReadsTheProfileOnlyAfterTheAllow() async throws {
        // Arrange
        let world = try await GetMessageCompositionTests.world(named: "resolve-person", encrypted: "included", scope: "readAndSend")
        let server = world.world.host.server
        let profile = RequestPattern(.get, pathPrefix: "/_matrix/client/v3/profile/")
        server.answerAlways(profile, with: .response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "no such user")))
        server.answerAlways(
            RequestPattern(.get, "/_matrix/client/v3/joined_rooms"), with: .response(.ok(["joined_rooms": [.string(GetMessageCompositionTests.plain)]])))
        server.answerAlways(
            RequestPattern(.get, pathPrefix: "/_matrix/client/v3/rooms/%21plain%3Afabric.test/state/m.room.create"),
            with: .response(.ok(["creator": "@alice:fabric.test", "room_version": "10"])))
        let before = server.exchanges.count

        // Act
        let call = await world.connection.call(10, "message_person", #"{"person":"@ghost:other.example","markdown":"Hello","wait_seconds":0}"#)[
            member: "result"]
        try await world.world.settle()
        let beforeAllow = Self.paths(server, after: before)
        let steps = await world.world.send("probe", ["probe": "accessSteps", "account": .string(world.world.account.rawValue)])
        let step = Self.elements(steps[member: "result"][member: "steps"]).first ?? .null
        _ = await world.world.send("answerAgentStep", ["step": step[member: "step"], "account": .string(world.world.account.rawValue), "allow": true])
        try await world.world.settle()
        let afterAllow = Self.paths(server, after: before)
        let parked = server.parked.map(\.request.path)
        let operation = call[member: "structuredContent"][member: "operation"]
        let report = await world.connection.call(11, "get_operation", String(decoding: JSONValue.object(["operation": operation]).encoded(), as: UTF8.self))[
            member: "result"]
        await world.world.stop(world.serving)

        // Assert
        #expect(call[member: "isError"] != true, "\(call)")
        #expect(beforeAllow.isEmpty, "\(beforeAllow)")
        #expect(step[member: "kind"] == "first_contact", "\(steps)")
        #expect(String(describing: step[member: "body"]).contains("has not looked them up"), "\(step)")
        #expect(afterAllow.contains { $0.hasPrefix("/_matrix/client/v3/profile/") }, "\(afterAllow), parked \(parked)")
        #expect(!afterAllow.contains("/_matrix/client/v3/createRoom"), "\(afterAllow)")
        #expect(report[member: "structuredContent"][member: "failure"][member: "code"] == "person_not_found", "\(report)")
    }

    /// Answers every way of looking an address up with `M_NOT_FOUND` (the directory, the room summary at its stable and
    /// unstable paths), so a look-up the code must not make is recorded as a request rather than left waiting.
    static func answerLookups(_ server: MemoryHomeserver) {
        let notFound = ServerOutcome.response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "not found"))
        for prefix in ["/_matrix/client/v3/directory/room/", "/_matrix/client/v1/room_summary/", "/_matrix/client/unstable/im.nheko.summary/"] {
            server.answerAlways(RequestPattern(.get, pathPrefix: prefix), with: notFound)
        }
    }

    /// The paths of the requests `server` received after its first `count`, the sync long polls left out (the account's
    /// own stream, which no tool call makes).
    static func paths(_ server: MemoryHomeserver, after count: Int) -> [String] {
        server.exchanges.dropFirst(count).map(\.request.path).filter { !$0.hasSuffix("/sync") }
    }

    /// The elements of an array value, none for anything else.
    static func elements(_ value: JSONValue) -> [JSONValue] {
        guard case .array(let elements) = value else {
            return []
        }
        return elements
    }
}
