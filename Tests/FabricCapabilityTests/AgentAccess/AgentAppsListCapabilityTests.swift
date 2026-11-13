import FabricAppRole
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The Apps list of Settings › Agents (agent access 4.5, 16) with two unsigned programs, as the person sees it, with
/// the agent and the client apps as they ship (the official MCP Python SDK through the shipped relay pump, each
/// measured as unsigned code at its own path): every unsigned program is titled "An unsigned program", so each row
/// also says what the program calls itself and where it lives, waiting and once allowed.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AgentAppsListCapabilityTests {
    /// A virtual environment's interpreter and its copy at another path ask to use Fabric: the list shows two rows
    /// named "An unsigned program" whose second lines differ, each naming the program's own name and its path; once
    /// the first is allowed through its sheet, its row keeps that line, and VoiceOver reads it with the row.
    @Test func twoUnsignedProgramsAreToldApartByTheirOwnNameAndWhereTheyLive() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            let venv = try await scenario.connectClient(to: agent, as: "unsigned:/Users/tester/tools/venv/bin/python3")
            let copy = try await scenario.connectClient(to: agent, as: "unsigned:/Users/tester/tools/copy/bin/python3")
            let first = try #require(try await venv.call("list_accounts").error?.decode(String.self, at: "request_code"))
            let second = try #require(try await copy.call("list_accounts").error?.decode(String.self, at: "request_code"))
            let agents = try await app.agentsPane(onRequest: first)
            try await app.settle("both requests listed") { Set(agents.facts.apps.rows.compactMap(\.request)) == [first, second] }
            let waiting = agents.facts.apps.rows

            // Act
            await app.act { agents.perform(.review(first)) }
            try await app.settle("the approval sheet") { agents.facts.approval?.code == first }
            var choice = try #require(agents.facts.approval).initialChoice
            choice.understood = true
            await app.act { agents.perform(.allow(first, choice)) }
            try await app.settle("the first program allowed") { agents.facts.apps.rows.contains { $0.request == nil && $0.status == AgentsCopy.canRead } }
            let decided = try #require(agents.facts.apps.rows.first { $0.request == nil })

            // Assert
            #expect(waiting.map(\.name) == ["An unsigned program", "An unsigned program"])
            let origins = waiting.compactMap(\.origin)
            #expect(Set(origins).count == 2, "\(origins)")
            #expect(origins.contains { $0.hasSuffix("/Users/tester/tools/venv/bin/python3") && $0.contains("\u{201C}mcp\u{201D}") }, "\(origins)")
            #expect(origins.contains { $0.hasSuffix("/Users/tester/tools/copy/bin/python3") }, "\(origins)")
            #expect(decided.origin == waiting.first { $0.request == first }?.origin)
            #expect(AgentsCopy.rowLabel(decided).contains("venv/bin/python3"))
        }
    }
}
