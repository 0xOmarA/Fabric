import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `get_operation` (agent access 15.15) through the production composition and the shipped relay: for an approved
/// client, a well-formed handle nothing names is `operation_not_found`, as another client's would be, while text that
/// is no handle is refused by the input schema as `invalid_argument`, so a guessed or mistyped handle reveals nothing.
/// A real operation is followed to `succeeded` with the event the server holds, another client's handle reads as
/// unknown, and a sent message's outcome can be rebuilt from committed data after a restart.
@Suite(.scratchDirectory, .serialized)
struct GetOperationToolTests {
    /// A well-formed handle nothing names answers `operation_not_found`, and text that is no handle `invalid_argument`.
    @Test func unknownHandleIsNotFoundAndMalformedTextIsRefusedForAnApprovedClient() async throws {
        try await MCPScenario.with { kit in
            let client = try await kit.client(.read)

            let unknown = ToolCallAnswer(try await client.callTool("get_operation", arguments: ["operation": "op_BBBBBBBBBBBBBBBBBBBBBB"]))
            let malformed = ToolCallAnswer(try await client.callTool("get_operation", arguments: ["operation": "not-a-handle"]))
            try await client.disconnect()
            await client.stop()

            #expect(unknown == ToolCallAnswer(isError: true, leadingCode: "operation_not_found"))
            #expect(malformed == ToolCallAnswer(isError: true, leadingCode: "invalid_argument"))
        }
    }
}

extension GetOperationToolTests {
    @Test func getOperationFollowsARenameThroughApproval() async throws {
        try await MCPScenario.with { kit in
            let client = try await kit.client(.readAndSend)
            let room = try kit.scratchRoom()
            let run = try await kit.pendingRename(in: room, through: client)

            let before = try await client.callTool("get_operation", arguments: ["operation": .string(run.operation)]).member("structured")
            try await kit.answerStepAndReadItsNews(run.step)
            let after = try await client.callTool("get_operation", arguments: ["operation": .string(run.operation)]).member("structured")
            let event = try await kit.nameEvent(in: room)
            try await client.disconnect()
            await client.stop()

            #expect(try before.decode(String.self, at: "state") == "waiting")
            #expect(try before.decode(Bool.self, at: "needs_you_in_fabric"))
            #expect(try after.decode(String.self, at: "state") == "succeeded")
            #expect(try after.member("outcome").decode(String.self, at: "event_id") == event)
        }
    }

    /// Another approved client's `get_operation` of the first client's handle answers `operation_not_found`, exactly as
    /// an unknown handle does, while the first client reads its operation.
    @Test func anotherClientsHandleIsNotFound() async throws {
        try await MCPScenario.with { kit in
            let owner = try await kit.client(.readAndSend)
            let other = try await kit.client(.readAndSend)
            let room = try kit.scratchRoom()
            let run = try await kit.pendingRename(in: room, through: owner)

            let own = ToolCallAnswer(try await owner.callTool("get_operation", arguments: ["operation": .string(run.operation)]))
            let foreign = ToolCallAnswer(try await other.callTool("get_operation", arguments: ["operation": .string(run.operation)]))
            try await owner.disconnect()
            await owner.stop()
            try await other.disconnect()
            await other.stop()

            #expect(own == ToolCallAnswer(isError: false, leadingCode: ""))
            #expect(foreign == ToolCallAnswer(isError: true, leadingCode: "operation_not_found"))
        }
    }

    /// After the send succeeded the agent process is replaced by a new one; a second connection to it reads the same
    /// event, the one the server holds, rebuilt from committed data by the tool's `outcome(of:)` rather than remembered
    /// by the call.
    @Test func getOperationRebuildsTheEventIdAfterAnAgentRestart() async throws {
        try await MCPScenario.with { kit in
            let client = try await kit.client(.readAndSend)
            let call = try await kit.callReadingItsNews(
                "send_message", ["conversation": .string(kit.world.plainRoom.rawValue), "markdown": "Before restart"], through: client)
            let first = try await kit.report(of: call, through: client)
            try await client.disconnect()
            await client.stop()

            try await kit.restartAgentAlone()
            let again = try await kit.connect(as: kit.lastApprovedIdentity)
            let rebuilt = try await kit.report(of: call, through: again)
            let sent = try await kit.rig.messages(in: kit.world.plainRoom, as: kit.world.bob).filter { $0.body == "Before restart" }.map(\.event)
            try await again.disconnect()
            await again.stop()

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
