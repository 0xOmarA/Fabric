import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `search_public_rooms` (agent access 15.9) through the production composition and the shipped relay, called by the
/// official MCP Python SDK: tuwunel's public room directory, searched by name, each room with whether alice joined it.
@Suite(.scratchDirectory, .serialized)
struct SearchPublicRoomsToolTests {
    /// Bob publishes a room in the directory; searching for its unique name finds it as a public room alice has not
    /// joined, with its name and one member.
    @Test func searchPublicRoomsFindsAPublishedRoom() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let name = kit.rig.tenant.name("Directory room")
            let created = try await kit.rig.tenant.request(
                RawAdminRequest(
                    method: .post, path: "/_matrix/client/v3/createRoom",
                    body: ["name": .string(name), "visibility": "public", "preset": "public_chat"]),
                as: kit.world.bob
            ).requiring(status: 200..<300, path: "createRoom")
            let room = try created.document().root.decode(RoomId.self, at: "room_id")
            await kit.rig.tenant.claim(room)
            let client = try await kit.client(.read)

            // Act
            let answer = try await client.callTool("search_public_rooms", arguments: ["query": .string(name)])
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try answer.decode(Bool.self, at: "is_error") == false)
            let rooms = try answer.member("structured").member("rooms").elements()
            let found = try #require(rooms.first { (try? $0.decode(RoomId.self, at: "id")) == room })
            #expect(try found.decode(String.self, at: "name") == name)
            #expect(try found.decode(String.self, at: "join_rule") == "public")
            #expect(try found.decode(Bool.self, at: "joined") == false)
            #expect(try found.decode(Int64.self, at: "member_count") == 1)
        }
    }
}

/// What the generic tests need to call `search_public_rooms` (agent access 17.4): a search the scenario's own public rooms
/// match (the world's public room and directory entries, and AA-G17's marker room), so the answer is never another
/// tenant's directory or empty; the default oracle (no state-changing request) is what a directory read must show.
extension SearchPublicRoomsToolTests: ToolCaseProvider {
    /// The scenario's public rooms.
    static let toolCase = ToolCase("search_public_rooms", arguments: ["query": .directorySearchTerm])
}
