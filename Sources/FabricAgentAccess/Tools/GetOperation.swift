internal import FabricMCP

/// `get_operation` (agent access 15.15): the state of an operation the calling client started and, once it succeeded,
/// its outcome, rebuilt by the tool that started it from committed data, so the answer is the same after an agent
/// restart, from another connection and with `agent.sqlite` recreated. An unknown handle, or another client's, is
/// `operation_not_found`.
enum GetOperation: OperationTool {
    /// The handle.
    struct Input: ToolInput {
        /// The operation.
        let operation: OperationHandle
        /// The shape.
        static let shape = ObjectShape(
            Input.init(operation:), Field("operation", \.operation, doc: "The operation handle a tool returned."))
    }

    /// The wire name.
    static let name: ToolName = "get_operation"
    /// The title.
    static let title: StaticString = "Get Operation"
    /// What the model reads.
    static let description: ToolDescription =
        "Check an operation that send_message or another tool started: its state and, when it succeeded, its result. Operations stay readable for about 7 days."
    /// Read Only: a client reads its own operations.
    static let scope = ScopeRule<Input>.read
    /// Reads Fabric's own records.
    static let effect = ToolEffect.readsLocalState

    /// The operation's report now.
    static func run(_ input: Input, _ context: OperationContext) async throws(ToolError) -> OperationReport<CatalogOutcome> {
        try await context.desk.report(of: input.operation)
    }
}
