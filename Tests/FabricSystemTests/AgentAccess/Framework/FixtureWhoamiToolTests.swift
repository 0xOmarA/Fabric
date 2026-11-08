import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_whoami` (agent access 7.8) through the production composition serving the fixture catalog: the shared
/// `account` field resolves to the only granted account when it is left out and to the named one when given, and an
/// account the client holds no grant on reads `account_not_found`.
@Suite(.scratchDirectory, .serialized)
struct FixtureWhoamiToolTests {
    /// With one granted account the call acts as alice with or without `account`; naming bob, whom the client has no
    /// grant on, is `account_not_found`.
    @Test func accountFieldResolvesToTheGrantedAccountOnly() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.read)
            let alice = kit.world.alice.user.userID.rawValue

            // Act
            let implicit = try await client.callTool("fixture_whoami", arguments: [:]).member("structured")
            let named = try await client.callTool("fixture_whoami", arguments: ["account": .string(alice)]).member("structured")
            let other = ToolCallAnswer(try await client.callTool("fixture_whoami", arguments: ["account": .string(kit.world.bob.userID.rawValue)]))
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try implicit.decode(String.self, at: "account") == alice)
            #expect(try named.decode(String.self, at: "account") == alice)
            #expect(other == ToolCallAnswer(isError: true, leadingCode: "account_not_found"))
        }
    }
}

/// What the generic tests need to call `fixture_whoami` (agent access 17.4): it takes only the optional account, and
/// the default oracle (no state-changing request) is what a read of the grant must show.
extension FixtureWhoamiToolTests: ToolCaseProvider {
    /// The all-synthesised case.
    static let toolCase = ToolCase("fixture_whoami")
}
