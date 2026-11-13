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

    /// A read of a conversation that does not exist fails with `conversation_not_found`; the sheet says what happened in
    /// words, "Failed: no such conversation" (read without the direction marks the sheet puts around an inserted
    /// phrase), and no entry's action or result shows a program's code, the refused send beside it included.
    @Test func aFailedCallSaysWhatHappenedInWords() async throws {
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
            let missing = try await client.call("read_messages", ["conversation": .string("!nothere:\(alice.userID.server.rawValue)")])
            _ = try await client.call("send_message", ["conversation": .string(room.rawValue), "markdown": "Not allowed", "wait_seconds": 0])
            let agents = try app.agentsPane
            let id = try app.chooseApp(named: "capability-agent", in: agents)
            let action = AgentActivityWords.action(tool: "read_messages", outcome: .failed(code: "conversation_not_found"))

            // Act
            await app.act { agents.perform(.showActivity(id)) }
            try await app.settle("the failed read listed") { agents.facts.activity?.entries.contains { $0.action == action } == true }
            let entries = try #require(agents.facts.activity?.entries)

            // Assert
            #expect(missing.errorCode == "conversation_not_found", "\(missing.text)")
            let result = entries.first { $0.action == action }?.result.filter { !"\u{2068}\u{2069}".contains($0) }
            #expect(result == "Failed: no such conversation")
            let coded = entries.filter { entry in
                [entry.action, entry.result].contains { $0.range(of: "[a-z]+_[a-z_]+", options: .regularExpression) != nil }
            }
            #expect(coded.isEmpty, "\(coded.map { "\($0.action): \($0.result)" })")
        }
    }
}
