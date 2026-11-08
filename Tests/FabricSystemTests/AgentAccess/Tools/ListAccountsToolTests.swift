import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `list_accounts` (agent access 15.1) through the production composition and the shipped relay, called by the
/// official MCP Python SDK: the one account the client's grant covers, with its kind, state and access as the grant
/// and the registry hold them.
@Suite(.scratchDirectory, .serialized)
struct ListAccountsToolTests {
    /// A client approved Read Only on alice's account lists exactly alice: a ready member account the client may read,
    /// encrypted conversations included, offering every read tool.
    @Test func listAccountsShowsTheGrantedAccount() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.read)

            // Act
            let answer = try await client.callTool("list_accounts", arguments: [:])
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try answer.decode(Bool.self, at: "is_error") == false)
            let accounts = try answer.member("structured").member("accounts").elements()
            #expect(accounts.count == 1)
            let alice = try #require(accounts.first)
            #expect(try alice.decode(UserId.self, at: "id") == kit.world.alice.user.userID)
            #expect(try alice.decode(String.self, at: "homeserver") == kit.world.alice.user.userID.server.rawValue)
            #expect(try alice.decode(String.self, at: "kind") == "member")
            #expect(try alice.decode(String.self, at: "state") == "ready")
            #expect(try alice.decode(String.self, at: "access") == "read")
            #expect(try alice.decode(String.self, at: "encrypted_conversations") == "included")
            #expect(try alice.member("unavailable_tools").elements().isEmpty)
        }
    }
}

/// What the generic tests need to call `list_accounts` (agent access 17.4): it takes no arguments, and the default
/// oracle (no state-changing request) is what a read of Fabric's own records must show.
extension ListAccountsToolTests: ToolCaseProvider {
    /// The all-synthesised case.
    static let toolCase = ToolCase("list_accounts")
}
