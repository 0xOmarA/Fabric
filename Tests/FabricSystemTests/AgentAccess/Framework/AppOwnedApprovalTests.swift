import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// A client asking while the app owns every account and the agent never owned one (agent access 4.3, 4.4;
/// `MCPOwner.app`, alice signed in through the app before the agent started): the agent owns nothing, so
/// before it MACs the request row it makes each registered account's sealing key available itself (EI 1.7's custody
/// check), and the app's approval sheet reads the request as verified on alice's account rather than damaged. The
/// approved client's next call then passes the agent's grant check, which verifies the grant under the same key.
@Suite(.scratchDirectory, .serialized)
struct AppOwnedApprovalTests {
    /// The first call's request row verifies on alice's account while the app owns it, and once approved through the
    /// app the client's call reaches the tool (an unknown handle is `operation_not_found`, not a refusal).
    @Test func requestMadeWhileTheAppOwnsTheAccountVerifiesAndItsApprovalHolds() async throws {
        try await MCPScenario.with(owner: .app, signIn: .throughApp) { kit in
            // Arrange
            let requester = try await kit.connect(as: "claude-asker")

            // Act
            let refused = ToolCallAnswer(try await requester.callTool("get_operation", arguments: ["operation": "op_AAAAAAAAAAAAAAAAAAAAAA"]))
            try await requester.disconnect()
            await requester.stop()
            try await kit.settle()
            let rows = try await kit.agent.command("probe", ["probe": "agentRequests", "account": .string(kit.world.alice.key.rawValue)])
            let approved = try await kit.client(.read)
            let call = ToolCallAnswer(try await approved.callTool("get_operation", arguments: ["operation": "op_BBBBBBBBBBBBBBBBBBBBBB"]))
            try await approved.disconnect()
            await approved.stop()

            // Assert
            let requests = try rows.member("requests").elements()
            #expect(refused == ToolCallAnswer(isError: true, leadingCode: "client_not_approved"))
            #expect(try requests.map { try $0.decode(Bool.self, at: "damaged") } == [false])
            #expect(try requests.first?.member("accounts").elements().map { try $0.decode(String.self) } == [kit.world.alice.key.rawValue])
            #expect(call == ToolCallAnswer(isError: true, leadingCode: "operation_not_found"))
        }
    }
}
