import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `list_conversations` (agent access 15.2) through the production composition and the shipped relay, called by the
/// official MCP Python SDK: alice's room list in the sidebar's order, invitations first, each conversation with its
/// membership and the preview of its latest message.
@Suite(.scratchDirectory, .serialized)
struct ListConversationsToolTests {
    /// Bob invites alice to a new room and writes in the plain room: the listing names the invitation first, from
    /// bob, then exactly the rooms alice joined, the plain room previewing bob's message; `filter: invites` names
    /// only the invitation, `filter: groups` the invitation and the joined rooms, none of them a direct chat, and
    /// `filter: direct` none of them; `query` with the separated room's name finds that room alone.
    @Test func listConversationsPutsInvitesFirstAndPreviewsTheLatestMessage() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let world = kit.world
            let body = kit.rig.tenant.name("Latest words")
            var created: RoomId?
            try await kit.atServer {
                let invited = try await kit.rig.tenant.request(
                    RawAdminRequest(
                        method: .post, path: "/_matrix/client/v3/createRoom",
                        body: ["name": .string(kit.rig.tenant.name("Invitation room")), "invite": [.string(world.alice.user.userID.rawValue)]]),
                    as: world.bob
                ).requiring(status: 200..<300, path: "createRoom")
                created = try invited.document().root.decode(RoomId.self, at: "room_id")
            }
            let invitation = try #require(created)
            await kit.rig.tenant.claim(invitation)
            try await kit.atServer {
                try await kit.rig.post(body, to: world.plainRoom, as: world.bob, transaction: "list-latest")
            }
            let client = try await kit.client(.read)

            // Act
            let all = try await client.callTool("list_conversations", arguments: [:]).member("structured").member("conversations").elements()
            let invites = try await client.callTool("list_conversations", arguments: ["filter": "invites"]).member("structured").member("conversations")
                .elements()
            let groups = try await client.callTool("list_conversations", arguments: ["filter": "groups"]).member("structured").member("conversations")
                .elements()
            let direct = try await client.callTool("list_conversations", arguments: ["filter": "direct"]).member("structured").member("conversations")
                .elements()
            let named = try await client.callTool("list_conversations", arguments: ["query": .string(kit.rig.tenant.name("Separated room"))])
                .member("structured").member("conversations").elements()
            try await client.disconnect()
            await client.stop()

            // Assert
            let ids = try all.map { try $0.decode(RoomId.self, at: "id") }
            #expect(ids.first == invitation)
            #expect(Set(ids.dropFirst()) == Set([world.plainRoom, world.separatedRoom] + world.scratchRooms))
            let first = try #require(all.first)
            #expect(try first.decode(String.self, at: "membership") == "invited")
            #expect(try first.decode(UserId.self, at: "invited_by") == world.bob.userID)
            let plain = try #require(all.first { (try? $0.decode(RoomId.self, at: "id")) == world.plainRoom })
            #expect(try plain.decode(String.self, at: "membership") == "joined")
            #expect(try plain.member("last_message").decode(String.self, at: "text_preview") == body)
            #expect(try invites.map { try $0.decode(RoomId.self, at: "id") } == [invitation])
            #expect(try Set(groups.map { try $0.decode(RoomId.self, at: "id") }) == Set([invitation, world.plainRoom, world.separatedRoom] + world.scratchRooms))
            #expect(direct.isEmpty)
            #expect(try named.map { try $0.decode(RoomId.self, at: "id") } == [world.separatedRoom])
        }
    }
}

/// What the generic tests need to call `list_conversations` (agent access 17.4): every argument is optional, and the
/// default oracle (no state-changing request) is what a read of conversations must show.
extension ListConversationsToolTests: ToolCaseProvider {
    /// The all-synthesised case.
    static let toolCase = ToolCase("list_conversations")
}
