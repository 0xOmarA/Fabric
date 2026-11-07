import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `get_operation` (agent access 15.15) through the production composition and the shipped relay: for an approved
/// client, a well-formed handle nothing names is `operation_not_found`, as another client's would be, while text that
/// is no handle is refused by the input schema as `invalid_argument`, so a guessed or mistyped handle reveals nothing.
/// The tests that follow a real operation to `succeeded`, read another client's handle and rebuild an outcome after an
/// agent restart need a command tool (`send_message`, W12.8; or the fixtures' `fixture_command`).
@Suite(.scratchDirectory, .serialized)
struct GetOperationToolTests {
    /// A well-formed handle nothing names answers `operation_not_found`, and text that is no handle `invalid_argument`.
    @Test func unknownHandleIsNotFoundAndMalformedTextIsRefusedForAnApprovedClient() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let approved = try await ApprovedAccessClient.start(on: rig, scope: "read")

            // Act
            let unknown = ToolCallAnswer(try await approved.client.callTool("get_operation", arguments: ["operation": "op_BBBBBBBBBBBBBBBBBBBBBB"]))
            let malformed = ToolCallAnswer(try await approved.client.callTool("get_operation", arguments: ["operation": "not-a-handle"]))
            try await approved.stop()

            // Assert
            #expect(unknown == ToolCallAnswer(isError: true, leadingCode: "operation_not_found"))
            #expect(malformed == ToolCallAnswer(isError: true, leadingCode: "invalid_argument"))
        }
    }
}

/// What the generic tests need to call `get_operation` (agent access 17.4): every argument is synthesised, and the
/// default oracle (no state-changing request) is what a read of Fabric's own records must show.
extension GetOperationToolTests: ToolCaseProvider {
    /// The all-synthesised case.
    static let toolCase = ToolCase("get_operation")
}
