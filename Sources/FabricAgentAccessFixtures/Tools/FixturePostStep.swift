internal import FabricAgentAccess
internal import FabricMCP
internal import FabricRuntime
internal import FabricWork

/// `fixture_post_step {}` (agent access 7, 7.4): a command tool over the test-only kind `fixture.access.compare`, whose
/// status goes `running`, then `needsUser(fixture_compare)`, a registered wait reason no initial kind uses, then
/// `succeeded` once the app host answers through `answerParkedIntent`. It proves the attention notice, the complete
/// waiting report with its handle (never an `input_required` result, whatever the request declared),
/// `needs_you_in_fabric`, and the park sheet's "Requested by" model.
enum FixturePostStep: CommandTool {
    /// Only the account.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?

        /// The shape.
        static let shape = ObjectShape(Input.init(account:), .account(\.account))
    }

    /// That the user compared.
    struct Outcome: ToolOutput, Hashable {
        /// Always true once it succeeded.
        let compared: Bool

        /// The shape.
        static let shape = ObjectShape(Outcome.init(compared:), Field("compared", \.compared, doc: "True: the user compared in Fabric."))
    }

    /// The wire name.
    static let name: ToolName = "fixture_post_step"
    /// The title.
    static let title: StaticString = "Fixture Post Step"
    /// What the model reads.
    static let description: ToolDescription =
        "Test fixture: starts fixture work that needs the user in Fabric after it starts; check it later with get_operation."
    /// Read and Send.
    static let scope = ScopeRule<Input>.readAndSend
    /// It acts in `converse`.
    static let actionClass = ActionClass.converse
    /// Each call adds a comparison.
    static let effect = ToolEffect.command(.adds)

    /// Submits one comparison.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        .submit(try context.drafts.prepare(FixtureCompareCommand(), in: nil))
    }

    /// Compared, from the kind's registered success.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        _ = try operation.result(as: FixtureCompareCommand.self)
        return Outcome(compared: true)
    }
}
