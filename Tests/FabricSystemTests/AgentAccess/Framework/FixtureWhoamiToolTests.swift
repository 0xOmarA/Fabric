import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_whoami` (agent access 6.2, 7.8) through the production composition serving the fixture catalog: the shared
/// `account` field resolves to the only granted account when it is left out and to the named one when given, an
/// account the client holds no grant on reads `account_not_found`, and with `from_server` the call also answers the
/// account's display name as its server holds it, read through `DirectoryReads` whoever owns the account. Each test
/// builds its own `ProcessRig`, scratch scope and `ServerFarm` tenant, so the suite runs without `.serialized`.
@Suite(.scratchDirectory)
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

    /// With `from_server` the call answers the display name tuwunel holds for alice, set at the server just before, so
    /// it was read from the server and not from the store: under `.app` through the request sender of the agent's
    /// on-demand episode, which acquires nothing while the app owns the account, and under `.agent` through the
    /// agent's own episode. Without `from_server` the answer names no display name.
    @Test(arguments: MCPOwner.allCases)
    func fromServerReadsTheDisplayNameTheServerHolds(owner: MCPOwner) async throws {
        try await MCPScenario.with(owner: owner, catalog: .withFixtures) { kit in
            // Arrange
            let name = kit.rig.tenant.name("Whoami Server Name")
            try await kit.giveAlice(displayName: name)
            let client = try await kit.client(.read)

            // Act
            let fromServer = try await client.callTool("fixture_whoami", arguments: ["from_server": true])
            let local = try await client.callTool("fixture_whoami", arguments: [:]).member("structured")
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try fromServer.decode(Bool.self, at: "is_error") == false)
            #expect(try fromServer.member("structured").decode(String.self, at: "display_name") == name)
            #expect(try fromServer.member("structured").decode(String.self, at: "account") == kit.world.alice.user.userID.rawValue)
            #expect((try? local.decode(String.self, at: "display_name")) == nil)
        }
    }
}

/// What the generic tests need to call `fixture_whoami` (agent access 7.8, 17.4): `from_server` on, with a setup that
/// gives alice a fresh display name at the server and a probe that requires the call's answer to name it, which proves
/// the scenario-owned setup hook and the framework's directory path in every generic test. The default oracle's other
/// half (no state-changing request) is what a profile read must show.
extension FixtureWhoamiToolTests: ToolCaseProvider {
    /// The display name the case's setup gives alice.
    static let freshName = SetupValue.tenantName("Whoami Fresh Name")

    /// The case with `from_server`.
    static let toolCase = ToolCase(
        "fixture_whoami", arguments: ["from_server": .literal(true)], effect: .answer(member: "display_name", equals: freshName),
        setup: { kit, _ in try await kit.giveAlice(displayName: kit.value(of: freshName)) })
}

extension MCPScenario {
    /// Sets alice's display name to `name` at the server, as she would from another client, and returns once the app
    /// host consumed the news when an app runs, else once the rig settled.
    fileprivate func giveAlice(displayName name: String) async throws {
        let alice = world.alice.user
        let change = { () async throws in
            _ = try await self.rig.tenant.request(
                RawAdminRequest(method: .put, path: "/_matrix/client/v3/profile/\(alice.userID.rawValue)/displayname", body: ["displayname": .string(name)]),
                as: alice
            ).requiring(status: 200..<300, path: "displayname")
        }
        switch owner {
        case .app:
            try await atServer(change)
        case .agent:
            try await change()
            try await rig.settle()
        }
    }
}
