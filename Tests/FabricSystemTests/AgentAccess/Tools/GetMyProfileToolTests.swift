import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `get_my_profile` (agent access 15.12) through the production composition and the shipped relay, called by the
/// official MCP Python SDK: the display name tuwunel holds for alice, read from the server.
@Suite(.scratchDirectory, .serialized)
struct GetMyProfileToolTests {
    /// After alice's display name is set at the server, the profile names it with `source: server`, with alice's ID,
    /// her server and the device Fabric signed in with, and says the name may be changed; `list_accounts` names it too,
    /// read from her own member events in the rooms the store holds.
    @Test func getMyProfileMatchesTuwunel() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let alice = kit.world.alice.user
            let name = kit.rig.tenant.name("Alice Profile")
            try await kit.atServer {
                _ = try await kit.rig.tenant.request(
                    RawAdminRequest(method: .put, path: "/_matrix/client/v3/profile/\(alice.userID.rawValue)/displayname", body: ["displayname": .string(name)]),
                    as: alice
                ).requiring(status: 200..<300, path: "displayname")
            }
            let client = try await kit.client(.read)

            // Act
            let answer = try await client.callTool("get_my_profile", arguments: [:])
            let accounts = try await client.callTool("list_accounts", arguments: [:]).member("structured").member("accounts").elements()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try answer.decode(Bool.self, at: "is_error") == false)
            let profile = try answer.member("structured")
            #expect(try profile.decode(UserId.self, at: "user_id") == alice.userID)
            #expect(try profile.decode(String.self, at: "display_name") == name)
            #expect(try profile.decode(String.self, at: "source") == "server")
            #expect(try profile.decode(String.self, at: "homeserver") == alice.userID.server.rawValue)
            #expect(try !profile.decode(String.self, at: "device_id").isEmpty)
            #expect(try profile.decode(Bool.self, at: "display_name_editable"))
            #expect(try accounts.map { try $0.decode(String.self, at: "display_name") } == [name])
        }
    }
}

/// What the generic tests need to call `get_my_profile` (agent access 17.4): it takes only the optional account, and
/// the default oracle (no state-changing request) is what a profile read must show.
extension GetMyProfileToolTests: ToolCaseProvider {
    /// The all-synthesised case.
    static let toolCase = ToolCase("get_my_profile")
}
