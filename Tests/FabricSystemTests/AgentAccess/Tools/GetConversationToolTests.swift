import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `get_conversation` (agent access 15.3) through the production composition and the shipped relay, called by the
/// official MCP Python SDK: the separated room's state as alice's store holds it, her role from its power levels, and
/// the tools she may use in it from the catalog's own gates.
@Suite(.scratchDirectory, .serialized)
struct GetConversationToolTests {
    /// The separated room, where bob created it and alice holds 50, reads as a joined group with its name, alice a
    /// moderator, bob an admin listed first and carol a member, and `read_messages` among the tools alice may use; a
    /// room alice is not in is `conversation_not_found`.
    @Test func getConversationListsMembersRolesAndActions() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let world = kit.world
            let client = try await kit.client(.read)
            let stranger = try await kit.rig.tenant.request(
                RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": .string(kit.rig.tenant.name("Not alice's"))]),
                as: world.carol
            ).requiring(status: 200..<300, path: "createRoom")
            let elsewhere = try stranger.document().root.decode(RoomId.self, at: "room_id")
            await kit.rig.tenant.claim(elsewhere)

            // Act
            let answer = try await client.callTool("get_conversation", arguments: ["conversation": .string(world.separatedRoom.rawValue)])
            let unknown = ToolCallAnswer(try await client.callTool("get_conversation", arguments: ["conversation": .string(elsewhere.rawValue)]))
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try answer.decode(Bool.self, at: "is_error") == false)
            let room = try answer.member("structured")
            #expect(try room.decode(RoomId.self, at: "id") == world.separatedRoom)
            #expect(try room.decode(String.self, at: "name") == kit.rig.tenant.name("Separated room"))
            #expect(try room.decode(String.self, at: "kind") == "group")
            #expect(try room.decode(String.self, at: "membership") == "joined")
            #expect(try room.decode(String.self, at: "your_role") == "moderator")
            #expect(try room.decode(Int64.self, at: "member_count") == 3)
            let members = try room.member("members").elements()
            let roles = try Dictionary(uniqueKeysWithValues: members.map { (try $0.decode(UserId.self, at: "person"), try $0.decode(String.self, at: "role")) })
            #expect(roles == [world.bob.userID: "admin", world.alice.user.userID: "moderator", world.carol.userID: "member"])
            #expect(try members.first?.decode(UserId.self, at: "person") == world.bob.userID)
            #expect(try room.decode([String].self, at: "available_actions").contains("read_messages"))
            #expect(unknown == ToolCallAnswer(isError: true, leadingCode: "conversation_not_found"))
        }
    }
}

/// What the generic tests need to call `get_conversation` (agent access 17.4): the plain room alice shares with bob.
extension GetConversationToolTests: ToolCaseProvider {
    /// The plain room.
    static let toolCase = ToolCase("get_conversation", arguments: ["conversation": .room(.plain)])
}
