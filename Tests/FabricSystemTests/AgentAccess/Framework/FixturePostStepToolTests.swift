import FabricAccount
import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// `fixture_post_step` (agent access 7, 7.4) through the production composition serving the fixture catalog: work over
/// `fixture.access.compare` that needs the user after it was submitted. It runs one step on the clock, then waits for
/// the user as `needsUser(fixture_compare)`: the agent posts its attention notice, a call reports it as a complete
/// waiting report with its handle and `needs_you_in_fabric` (never `input_required`, though the call declared form
/// elicitation), the park sheet's "Requested by" model names the tool, the reason, the client that started it with its
/// name and icon, the compare kind's preview and the grant that covers it, and once the app host answers through
/// `answerParkedIntent` the run succeeds.
@Suite(.scratchDirectory)
struct FixturePostStepToolTests {
    /// The run reads `running`, then, a step later, waits for the user; a retry of the call from a connection that
    /// declares form elicitation answers the complete waiting report; the attention notice and the park sheet's model
    /// name it; the app's Retry finishes it.
    @Test func postStepWaitsForTheUserInFabricThenSucceedsOnceAnswered() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let arguments: JSONObject = ["client_request_id": "compare-1", "wait_seconds": 0]
            let started = try await client.callTool("fixture_post_step", arguments: arguments).member("structured")
            let operation = try started.decode(String.self, at: "operation")
            try await kit.settle()
            let running = try await FixturePostStepRun.read(operation, through: client)

            // Act
            try await kit.rig.advance(by: .milliseconds(200))
            try await kit.settle()
            let waiting = try await FixturePostStepRun.read(operation, through: client)
            let forms = try await kit.connect(as: kit.lastApprovedIdentity, answeringForms: "accept")
            var retry = arguments
            retry["wait_seconds"] = 5
            let retried = try await forms.callRound("fixture_post_step", arguments: retry)
            try await forms.disconnect()
            await forms.stop()
            let notices = try FixturePostStepRun.attentionNotices(kit, for: operation)
            let parked = try await kit.agent.command("probe", ["probe": "parkedAgentWork", "account": .string(kit.world.alice.key.rawValue)])
                .member("operations").elements()
            try await FixturePostStepRun.answer(kit, operation)
            let finished = try await FixturePostStepRun.read(operation, through: client)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try running.decode(String.self, at: "state") == "running")
            #expect(try FixturePostStepRun.waiting(waiting) == "waiting fixture_compare needs_you_in_fabric")
            guard case .answered(let answer) = retried else {
                Issue.record("a call joining the waiting run asked for input")
                return
            }
            let report = try answer.member("structured")
            #expect(try report.decode(String.self, at: "operation") == operation)
            #expect(try FixturePostStepRun.waiting(report) == "waiting fixture_compare needs_you_in_fabric")
            #expect(notices == 1)
            #expect(try parked.map { "\(try $0.decode(String.self, at: "tool")) \(try $0.decode(String.self, at: "wait"))" } == ["fixture_post_step fixture_compare"])
            let requestedBy = try parked.map(FixturePostStepRun.requestedBy)
            #expect(requestedBy == [FixturePostStepRun.requestedBy(client: kit.lastApprovedIdentity)])
            #expect(try finished.decode(String.self, at: "state") == "succeeded")
            #expect(try finished.member("outcome").decode(Bool.self, at: "compared"))
        }
    }
}

/// What the generic tests need to call `fixture_post_step` (agent access 17.4): no arguments; the run then waits for the
/// user without sending anything to the server.
extension FixturePostStepToolTests: ToolCaseProvider {
    /// The all-synthesised case.
    static let toolCase = ToolCase("fixture_post_step")
}

/// Reads and answers of one `fixture_post_step` run.
enum FixturePostStepRun {
    /// The run's report as `get_operation` reads it.
    static func read(_ operation: String, through client: MCPClientPeer) async throws -> JSONView {
        try await client.callTool("get_operation", arguments: ["operation": .string(operation)]).member("structured")
    }

    /// `state waiting needs_you_in_fabric` of a waiting report.
    static func waiting(_ report: JSONView) throws -> String {
        let needs = (try? report.decode(Bool.self, at: "needs_you_in_fabric")) == true ? " needs_you_in_fabric" : ""
        return "\(try report.decode(String.self, at: "state")) \((try? report.decode(String.self, at: "waiting")) ?? "-")\(needs)"
    }

    /// The command bytes of a handle, in hex.
    static func command(of operation: String) throws -> String {
        var text = String(operation.dropFirst(3)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 {
            text += "="
        }
        guard let bytes = Data(base64Encoded: text) else {
            throw FixturePostStepFailure.notAHandle(operation)
        }
        return bytes.map { byte in String(byte >> 4, radix: 16) + String(byte & 0x0f, radix: 16) }.joined()
    }

    /// How many attention notices the agent posted for the run.
    static func attentionNotices(_ kit: MCPScenario, for operation: String) throws -> Int {
        let hex = try command(of: operation)
        return try SharedNotificationCenter(file: kit.rig.center).state().adds.filter { notification in
            guard case .agentAccess(.operation(_, let command)) = notification.request.activation.destination else {
                return false
            }
            return command.bytes.map { byte in String(byte >> 4, radix: 16) + String(byte & 0x0f, radix: 16) }.joined() == hex
        }.count
    }

    /// The "Requested by" block of a parked operation as the `parkedAgentWork` probe reads it: the client, its name and
    /// icon, the command's preview and whether the client's grant still covers the operation.
    static func requestedBy(_ operation: JSONView) throws -> JSONValue {
        [
            "client": try operation.member("client").value(), "clientName": try operation.member("clientName").value(),
            "icon": try operation.member("icon").value(), "preview": try operation.member("preview").value(),
            "coverage": try operation.member("coverage").value(),
        ]
    }

    /// The block for a run `client` started: the test listener measures it as signed by `TESTTEAM01` with the client's
    /// name as its signing identifier and no bundle (so the generic icon), its grant covers alice's account, and
    /// `fixture.access.compare`'s preview is its one fixed row.
    static func requestedBy(client: String) -> JSONValue {
        let key = ClientCode.signed(team: TeamIdentifier("TESTTEAM01"), identifier: SigningIdentifier(client)).key
        return [
            "client": .string(key.hex), "clientName": .string(client), "icon": "generic",
            "preview": ["rows": [["label": "Change", "value": "Compare the fixture's values"]], "stepLine": nil], "coverage": "covered",
        ]
    }

    /// The park sheet's Retry through the app host's `answerParkedIntent`, then a settle.
    static func answer(_ kit: MCPScenario, _ operation: String) async throws {
        try await kit.answerParkedIntent(operation: try command(of: operation))
    }
}

/// Why a run's handle could not be read.
enum FixturePostStepFailure: Error, Equatable {
    /// The text is no handle.
    case notAHandle(String)
}
