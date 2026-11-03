internal import FabricMCP

/// `cancel_operation` (agent access 15.16): cancels an operation the calling client started that has not finished,
/// through the gateway's cancel route, which runs no class check and needs no step: `work.withdrawCommand` while the
/// command is only in the inbox, the kind's cancel value once it is imported, `not_cancellable` for a kind with none.
/// A finished operation returns its final report unchanged; another client's handle is `operation_not_found`.
enum CancelOperation: OperationTool {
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
        "Cancel an operation that has not finished, such as a message still waiting to be sent. A message that was already sent cannot be cancelled."
    /// Read and Send: only such a client has operations to cancel.
    static let scope = ScopeRule<Input>.readAndSend
    /// Withdraws the caller's own operation.
    static let effect = ToolEffect.command(.removes)

    /// The operation's report after the cancel route.
    static func run(_ input: Input, _ context: OperationContext) async throws(ToolError) -> OperationReport<CatalogOutcome> {
        try await context.desk.cancel(input.operation)
    }
}
