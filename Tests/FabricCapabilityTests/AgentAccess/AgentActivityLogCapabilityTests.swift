import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// What the activity sheet of Settings › Agents shows of calls that did not do what they asked (agent access 11), with
/// the agent and the client app as they ship (the official MCP Python SDK through the shipped relay pump), read from
/// the sheet's entries as the app's activity reader gives them: what each call tried to touch, and how it ended in
/// words a person reads.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AgentActivityLogCapabilityTests {
    /// A Read Only app's send to Plans is refused for its scope before its account is resolved; its entry still names
    /// Alice's account, her only one, and Plans, the conversation the call named, refused as read only.
    @Test func aRefusalForScopeNamesTheAccountAndConversationTheCallNamed() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let client = try await scenario.connectClient(to: agent, as: "capability-agent")
            try await app.approve(client, readAndSend: false)
            let refused = try await client.call("send_message", ["conversation": .string(room.rawValue), "markdown": "Not allowed", "wait_seconds": 0])
            let agents = try app.agentsPane
            let id = try app.chooseApp(named: "capability-agent", in: agents)
            let action = AgentActivityWords.action(tool: "send_message", outcome: .refused(code: "scope_insufficient"))

            // Act
            await app.act { agents.perform(.showActivity(id)) }
            try await app.settle("the refused send listed") { agents.facts.activity?.entries.contains { $0.action == action } == true }
            let entry = try #require(agents.facts.activity?.entries.first { $0.action == action })

            // Assert
            #expect(refused.errorCode == "scope_insufficient", "\(refused.text)")
            #expect(entry.account == alice.userID.rawValue)
            #expect(entry.conversation == "Plans")
            #expect(entry.result == AgentActivityWords.result(.refused(code: "scope_insufficient"), count: 1))
        }
    }

    /// An approved app's read of a resource Fabric does not offer is answered "not found" before any tool runs; it is
    /// still listed once, as a failed read of a resource on Alice's account, the account its URI names.
    @Test func aReadOfAResourceThatIsNotThereIsListedOnceAsAFailedRead() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            let client = try await scenario.connectClient(to: agent, as: "capability-agent")
            try await app.approve(client, readAndSend: false)
            let missing = try? await client.peer.readResource("fabric://account/\(alice.userID.rawValue)/nothing-here")
            let agents = try app.agentsPane
            let id = try app.chooseApp(named: "capability-agent", in: agents)
            let action = AgentActivityWords.action(tool: "read_resource", outcome: .failed(code: "resource_not_found"))

            // Act
            await app.act { agents.perform(.showActivity(id)) }
            try await app.settle("the failed read listed") { agents.facts.activity?.entries.contains { $0.action == action } == true }
            let entries = try #require(agents.facts.activity?.entries.filter { $0.action == action })

            // Assert
            #expect(missing == nil)
            #expect(entries.count == 1)
            #expect(entries.first?.account == alice.userID.rawValue)
            #expect(entries.first?.conversation == AgentActivityCopy.noConversation)
            #expect(entries.first?.result == AgentActivityWords.result(.failed(code: "resource_not_found"), count: 1))
            #expect(!action.contains("_"), "\(action)")
        }
    }
}
