internal import FabricAgentAccess
internal import FabricMCP
internal import FabricRuntime
internal import FabricWork

/// `fixture_confirm {question}` (agent access 7, 7.4): a command tool whose body asks `interaction.confirm` and, once
/// confirmed, submits `fixture.access.step` with one held step; its outcome is `{confirmed: true}`, and a declined
/// confirmation is `confirmation_declined`. It proves the path a later "are you sure" tool takes: the re-run body
/// submits exactly once, a replayed confirmation token or `requestState` submits nothing more, the argument digest leaves
/// `confirmation` out (a retry carrying the token and the same `client_request_id` joins the first operation), and the
/// same id with other arguments is `request_id_conflict`.
enum FixtureConfirm: CommandTool {
    /// The question's label.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// A snake_case label for what is confirmed, part of the argument digest.
        let question: OperationCode

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:question:), .account(\.account),
            Field("question", \.question, doc: "A snake_case label for what the user confirms."))
    }

    /// That the user confirmed.
    struct Outcome: ToolOutput, Hashable {
        /// Always true: an unconfirmed call submits nothing.
        let confirmed: Bool

        /// The shape.
        static let shape = ObjectShape(Outcome.init(confirmed:), Field("confirmed", \.confirmed, doc: "True: the user confirmed."))
    }

    /// The prompt the body asks.
    static let prompt = ConfirmationPrompt(key: "fixture_confirm", text: "Run the fixture's confirmed step?")

    /// The wire name.
    static let name: ToolName = "fixture_confirm"
    /// The title.
    static let title: StaticString = "Fixture Confirm"
    /// What the model reads.
    static let description: ToolDescription =
        "Test fixture: asks the user to confirm, then starts a fixture run of one step; check it later with get_operation."
    /// Read and Send.
    static let scope = ScopeRule<Input>.readAndSend
    /// The run acts in `converse`.
    static let actionClass = ActionClass.converse
    /// Each confirmed call adds a run.
    static let effect = ToolEffect.command(.adds)

    /// Asks, then submits one run of one step.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        try context.interaction.confirm(prompt)
        return .submit(try context.drafts.prepare(FixtureStepCommand(label: input.question.rawValue, holdSteps: 1, failWith: nil), in: nil))
    }

    /// Confirmed, once the run succeeded.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        _ = try operation.result(as: FixtureStepCommand.self)
        return Outcome(confirmed: true)
    }
}
