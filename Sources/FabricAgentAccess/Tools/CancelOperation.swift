internal import FabricMCP

/// `cancel_operation` (agent access 15.16): cancels an operation the calling client started that has not finished,
/// through the gateway's cancel route, which runs no class check and needs no step: `work.withdrawCommand` while the
/// command is only in the inbox, the kind's cancel value once it is imported, `not_cancellable` for a kind with none.
/// A finished operation returns its final report unchanged; another client's handle is `operation_not_found`. A cancel
/// that came too late, a message that may already have been delivered, is `too_late_to_cancel` and changes nothing: the
/// message is sent if it was not, and `get_operation` reports it as it goes on. A cancel never answers as if it worked
/// when it did not.
enum CancelOperation: OperationTool {
    /// `too_late_to_cancel`.
    typealias Failure = CancelOperationFailure

    /// The handle.
    struct Input: ToolInput {
        /// The operation.
        let operation: OperationHandle
        /// The shape.
        static let shape = ObjectShape(
            Input.init(operation:), Field("operation", \.operation, doc: "The operation handle a tool returned."))
    }

    /// The wire name.
    static let name: ToolName = "cancel_operation"
    /// The title.
    static let title: StaticString = "Cancel Operation"
    /// What the model reads.
    static let description: ToolDescription =
        "Cancel an operation that has not finished, such as a message still waiting to be sent. A message that was already sent, or that may already have been delivered, cannot be cancelled: the answer is too_late_to_cancel, and a message that was not delivered is still sent."
    /// Read and Send: only such a client has operations to cancel.
    static let scope = ScopeRule<Input>.readAndSend
    /// Withdraws the caller's own operation.
    static let effect = ToolEffect.command(.removes)

    /// The operation's report after the cancel route.
    static func run(_ input: Input, _ context: OperationContext) async throws(ToolError) -> OperationReport<CatalogOutcome> {
        switch try await context.desk.cancel(input.operation) {
        case .report(let report):
            return report
        case .tooLate:
            throw .domain(CancelOperationFailure.tooLate, filling: FailureValues())
        }
    }
}

/// `cancel_operation`'s own failure (agent access 5.8, 10.2).
enum CancelOperationFailure: ToolDomainFailure {
    /// The operation may already have taken effect (a message may have been delivered): nothing was cancelled.
    case tooLate

    /// `too_late_to_cancel`, final.
    var registration: DomainFailureRegistration {
        switch self {
        case .tooLate:
            DomainFailureRegistration(
                code: "too_late_to_cancel", retryable: false,
                template: "This message may already have been delivered, so it can no longer be cancelled. If it was not delivered, Fabric will still send it. Call get_operation for its state.")
        }
    }
}
