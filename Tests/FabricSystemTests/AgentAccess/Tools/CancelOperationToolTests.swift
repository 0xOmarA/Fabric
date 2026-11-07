import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `cancel_operation` (agent access 15.16) through the production composition and the shipped relay: for an approved
/// client, a well-formed handle nothing names is `operation_not_found`, as another client's would be, while text that
/// is no handle is refused by the input schema as `invalid_argument`, so a guessed or mistyped handle withdraws nothing
/// and reveals nothing. The tests that withdraw a queued send, return a sent message's final report and withdraw a
/// pending step need a command tool (`send_message` and `message_person`, W12.8; or the fixtures' `fixture_command`
/// and `fixture_step`).
@Suite(.scratchDirectory, .serialized)
struct CancelOperationToolTests {
    /// A well-formed handle nothing names answers `operation_not_found`, and text that is no handle `invalid_argument`.
    @Test func unknownHandleIsNotFoundAndMalformedTextIsRefusedForAnApprovedClient() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let approved = try await ApprovedAccessClient.start(on: rig, scope: "readAndSend")

            // Act
            let unknown = ToolCallAnswer(try await approved.client.callTool("cancel_operation", arguments: ["operation": "op_BBBBBBBBBBBBBBBBBBBBBB"]))
            let malformed = ToolCallAnswer(try await approved.client.callTool("cancel_operation", arguments: ["operation": "not-a-handle"]))
            try await approved.stop()

            // Assert
            #expect(unknown == ToolCallAnswer(isError: true, leadingCode: "operation_not_found"))
            #expect(malformed == ToolCallAnswer(isError: true, leadingCode: "invalid_argument"))
        }
    }
}

/// What the generic tests need to call `cancel_operation` (agent access 17.4): every argument is synthesised, and the
/// default oracle (no state-changing request) holds for a withdrawal of nothing.
extension CancelOperationToolTests: ToolCaseProvider {
    /// The all-synthesised case.
    static let toolCase = ToolCase("cancel_operation")
}
