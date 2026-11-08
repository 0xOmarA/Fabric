import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `get_operation` (agent access 15.15) through the production composition and the shipped relay: for an approved
/// client, a well-formed handle nothing names is `operation_not_found`, as another client's would be, while text that
/// is no handle is refused by the input schema as `invalid_argument`, so a guessed or mistyped handle reveals nothing.
/// A real operation is followed to `succeeded` with the event the server holds, another client's handle reads as
/// unknown, and the outcome is rebuilt from committed data after the agent restarted. Until W12.8's `send_message`,
/// the operation is an allowed `fixture_step`, whose command is a queued message send.
@Suite(.scratchDirectory, .serialized)
struct GetOperationToolTests {
    /// A well-formed handle nothing names answers `operation_not_found`, and text that is no handle `invalid_argument`.
    @Test func unknownHandleIsNotFoundAndMalformedTextIsRefusedForAnApprovedClient() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.read)

            // Act
            let unknown = ToolCallAnswer(try await client.callTool("get_operation", arguments: ["operation": "op_BBBBBBBBBBBBBBBBBBBBBB"]))
            let malformed = ToolCallAnswer(try await client.callTool("get_operation", arguments: ["operation": "not-a-handle"]))
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(unknown == ToolCallAnswer(isError: true, leadingCode: "operation_not_found"))
            #expect(malformed == ToolCallAnswer(isError: true, leadingCode: "invalid_argument"))
        }
    }
}

extension GetOperationToolTests {
    /// The step allowed through the app, the queued send leaves, and `get_operation` reads `succeeded` with the event
    /// the server holds, having read `waiting` with `needs_you_in_fabric` before the Allow.
    @Test func getOperationFollowsAQueuedSendToSucceeded() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let run = try await FixtureStepRun.start(kit, through: client)

            // Act
            let before = try await run.read(through: client).member("structured")
            try await kit.answerStep(run.step, allow: true)
            let after = try await run.read(through: client).member("structured")
            let sent = try await FixtureStepRun.messages(kit)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try before.decode(String.self, at: "state") == "waiting")
            #expect(try before.decode(Bool.self, at: "needs_you_in_fabric"))
            #expect(try after.decode(String.self, at: "state") == "succeeded")
            #expect(try [after.member("outcome").decode(String.self, at: "event_id")] == sent)
        }
    }

    /// Another approved client's `get_operation` of the first client's handle answers `operation_not_found`, exactly as
    /// an unknown handle does, while the first client reads its operation.
    @Test func anotherClientsHandleIsNotFound() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let owner = try await kit.client(.readAndSend)
            let other = try await kit.client(.readAndSend)
            let run = try await FixtureStepRun.start(kit, through: owner)

            // Act
            let own = ToolCallAnswer(try await run.read(through: owner))
            let foreign = ToolCallAnswer(try await run.read(through: other))
            try await owner.disconnect()
            await owner.stop()
            try await other.disconnect()
            await other.stop()

            // Assert
            #expect(own == ToolCallAnswer(isError: false, leadingCode: ""))
            #expect(foreign == ToolCallAnswer(isError: true, leadingCode: "operation_not_found"))
        }
    }

    /// After the send succeeded the agent process is replaced by a new one; a second connection to it reads the same
    /// event, the one the server holds, rebuilt from committed data by the tool's `outcome(of:)` rather than remembered
    /// by the call.
    @Test func getOperationRebuildsTheEventIdAfterAnAgentRestart() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let run = try await FixtureStepRun.start(kit, through: client)
            try await kit.answerStep(run.step, allow: true)
            let first = try await run.read(through: client).member("structured")
            try await client.disconnect()
            await client.stop()

            // Act
            try await kit.restartAgentAlone()
            let again = try await kit.connect(as: "claude-test")
            let rebuilt = try await run.read(through: again).member("structured")
            let sent = try await FixtureStepRun.messages(kit)
            try await again.disconnect()
            await again.stop()

            // Assert
            #expect(try rebuilt.decode(String.self, at: "state") == "succeeded")
            #expect(
                try rebuilt.member("outcome").decode(String.self, at: "event_id") == first.member("outcome").decode(String.self, at: "event_id"))
            #expect(try [rebuilt.member("outcome").decode(String.self, at: "event_id")] == sent)
        }
    }
}

/// What the generic tests need to call `get_operation` (agent access 17.4): every argument is synthesised, and the
/// default oracle (no state-changing request) is what a read of Fabric's own records must show.
extension GetOperationToolTests: ToolCaseProvider {
    /// The all-synthesised case.
    static let toolCase = ToolCase("get_operation")
}
