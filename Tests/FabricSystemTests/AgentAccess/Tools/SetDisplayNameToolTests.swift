import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `set_display_name` (agent access 15.13) through the production composition, the shipped relay and the official MCP
/// SDK: the new name reaches the server's profile and alice's member events, as bob reads them, and the same call again
/// is `already_done` with nothing sent.
@Suite(.scratchDirectory, .serialized)
struct SetDisplayNameToolTests {
    /// The call succeeds with the new name; bob reads it in alice's profile and in her member event of the room they
    /// share; the second call answers `already_done` with it, and alice's hosts send nothing.
    @Test func setDisplayNameReachesBobThenIsAlreadyDone() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let alice = kit.world.alice.user.userID
            let name = "Alice From The Agent"
            let arguments: JSONObject = ["display_name": .string(name)]

            // Act
            let call = try await kit.callReadingItsNews("set_display_name", arguments, through: client)
            let report = try await kit.report(of: call, through: client)
            let profile = try await kit.rig.tenant.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/profile/\(alice.rawValue)/displayname"), as: kit.world.bob
            ).requiring(status: 200..<300, path: "profile").document().root.decode(String.self, at: "displayname")
            let member = try await kit.rig.tenant.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(kit.world.plainRoom.rawValue)/state/m.room.member/\(alice.rawValue)"),
                as: kit.world.bob
            ).requiring(status: 200..<300, path: "member").document().root.decode(String.self, at: "displayname")
            let mark = try await kit.requestMark()
            let again = try await client.callTool("set_display_name", arguments: arguments.merging(["wait_seconds": 0])).member("structured")
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.member("outcome").decode(String.self, at: "display_name") == name)
            #expect(profile == name)
            #expect(member == name)
            #expect(try again.decode(Bool.self, at: "already_done"))
            #expect(try again.member("outcome").decode(String.self, at: "display_name") == name)
            #expect(requests.isEmpty)
        }
    }
}

/// What the generic tests need to call `set_display_name` (agent access 17.4): a name no world account has.
extension SetDisplayNameToolTests: ToolCaseProvider {
    /// The name.
    static let toolCase = ToolCase("set_display_name", arguments: ["display_name": .literal("Generic Case Name")])
}
