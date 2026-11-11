import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_confirm` (agent access 7, 7.4) through the production composition serving the fixture catalog: a command
/// tool whose body asks a confirmation before it submits a fixture run of one held step. Its re-run body submits once,
/// a replayed confirmation token or `requestState` submits nothing more, a retry that carries the used token and the same
/// `client_request_id` joins the first operation while the same id with other arguments is `request_id_conflict`, and a
/// declined confirmation is `confirmation_declined` with nothing submitted.
@Suite(.scratchDirectory)
struct FixtureConfirmToolTests {
    /// A client that declares no elicitation gets `confirmation_required` with a token and nothing is submitted; the
    /// call again with the token submits one run; the same token a third time asks again and submits nothing more.
    @Test func tokenSubmitsOnceAfterTheRerunAndAReplaySubmitsNothingMore() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let arguments: JSONObject = ["question": "go_ahead", "wait_seconds": 0]

            // Act
            let asked = try await client.callTool("fixture_confirm", arguments: arguments)
            let token = try FixtureConfirmation.token(of: asked)
            try await kit.settle()
            let beforeConfirming = try await kit.agentOperationTools()
            var confirming = arguments
            confirming["confirmation"] = .string(token)
            let confirmed = try await client.callTool("fixture_confirm", arguments: confirming)
            try await kit.settle()
            let replayed = ToolCallAnswer(try await client.callTool("fixture_confirm", arguments: confirming))
            try await kit.settle()
            let live = try await kit.agentOperationTools()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(ToolCallAnswer(asked) == ToolCallAnswer(isError: true, leadingCode: "confirmation_required"))
            #expect(beforeConfirming == [])
            #expect(try confirmed.member("structured").decode(String.self, at: "operation").hasPrefix("op_"))
            #expect(replayed == ToolCallAnswer(isError: true, leadingCode: "confirmation_required"))
            #expect(live == ["fixture_confirm"])
        }
    }

    /// A modern client that declares form elicitation gets `input_required` with one form request; the round with the
    /// state and an accepting answer submits one run, and replaying that state and answer asks again and submits
    /// nothing more.
    @Test func requestStateSubmitsOnceAndAReplaySubmitsNothingMore() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let approved = try await kit.client(.readAndSend)
            try await approved.disconnect()
            await approved.stop()
            let client = try await kit.connect(as: kit.lastApprovedIdentity, answeringForms: "accept")
            let arguments: JSONObject = ["question": "go_ahead", "wait_seconds": 0]

            // Act
            let asked = try await client.callRound("fixture_confirm", arguments: arguments)
            guard case .inputRequired(let keys, let state) = asked else {
                Issue.record("the first round was answered, not asked")
                return
            }
            let confirmed = try await client.callRound("fixture_confirm", arguments: arguments, requestState: state, answer: "accept", keys: keys)
            try await kit.settle()
            let replayed = try await client.callRound("fixture_confirm", arguments: arguments, requestState: state, answer: "accept", keys: keys)
            try await kit.settle()
            let live = try await kit.agentOperationTools()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(keys.count == 1)
            #expect(try FixtureConfirmation.operation(of: confirmed)?.hasPrefix("op_") == true)
            #expect(FixtureConfirmation.asksAgain(replayed))
            #expect(live == ["fixture_confirm"])
        }
    }

    /// With a `client_request_id`, the call confirmed with its token starts a run; the retry that carries the same token
    /// and id joins that run (one handle, one live run), while the same id with other arguments and the token is
    /// `request_id_conflict`.
    @Test func retryWithTheTokenJoinsTheFirstOperationAndOtherArgumentsConflict() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let arguments: JSONObject = ["question": "go_ahead", "client_request_id": "confirm-1", "wait_seconds": 0]
            let token = try FixtureConfirmation.token(of: try await client.callTool("fixture_confirm", arguments: arguments))
            var confirming = arguments
            confirming["confirmation"] = .string(token)
            var other = confirming
            other["question"] = "something_else"

            // Act
            let first = try await client.callTool("fixture_confirm", arguments: confirming)
            try await kit.settle()
            let retried = try await client.callTool("fixture_confirm", arguments: confirming)
            let conflicting = ToolCallAnswer(try await client.callTool("fixture_confirm", arguments: other))
            try await kit.settle()
            let live = try await kit.agentOperationTools()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(
                try retried.member("structured").decode(String.self, at: "operation") == first.member("structured").decode(String.self, at: "operation"))
            #expect(conflicting == ToolCallAnswer(isError: true, leadingCode: "request_id_conflict"))
            #expect(live == ["fixture_confirm"])
        }
    }

    /// A client whose user declines the form gets `confirmation_declined`, and nothing is submitted.
    @Test func declinedConfirmationSubmitsNothing() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let approved = try await kit.client(.readAndSend)
            try await approved.disconnect()
            await approved.stop()
            let client = try await kit.connect(as: kit.lastApprovedIdentity, answeringForms: "decline")

            // Act
            let answer = ToolCallAnswer(try await client.callTool("fixture_confirm", arguments: ["question": "go_ahead", "wait_seconds": 0]))
            try await kit.settle()
            let live = try await kit.agentOperationTools()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(answer == ToolCallAnswer(isError: true, leadingCode: "confirmation_declined"))
            #expect(live == [])
        }
    }
}

/// What the generic tests need to call `fixture_confirm` (agent access 17.4): a question, and the default oracle, since
/// a call without its confirmation submits nothing and a confirmed run sends nothing to the server.
extension FixtureConfirmToolTests: ToolCaseProvider {
    /// The case.
    static let toolCase = ToolCase("fixture_confirm", arguments: ["question": .literal("generic")])
}

/// What a `fixture_confirm` answer says.
enum FixtureConfirmation {
    /// The confirmation token of a `confirmation_required` refusal.
    static func token(of answer: JSONView) throws -> String {
        try answer.member("meta").member("app.fabric/error").decode(String.self, at: "confirmation")
    }

    /// The operation handle a round answered with, `nil` when it asked or answered without one.
    static func operation(of round: MCPCallRound) throws -> String? {
        guard case .answered(let answer) = round else {
            return nil
        }
        return try? answer.member("structured").decode(String.self, at: "operation")
    }

    /// Whether the round asked for input again.
    static func asksAgain(_ round: MCPCallRound) -> Bool {
        guard case .inputRequired = round else {
            return false
        }
        return true
    }
}
