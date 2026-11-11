internal import FabricAgentAccess
internal import FabricCore
internal import FabricMCP
internal import FabricWork

/// `fixture_command {label, hold_steps, fail_with}` (agent access 7, 7.2, 7.3): a command tool over the test-only kind
/// `fixture.access.step`, so the durable-command mechanism (6.3) runs end to end before a real write tool needs it: the
/// handle returns before the run completes, the state moves `queued`, `running` (with the held steps as progress) and
/// `succeeded` on the injected clock, a repeated `client_request_id` names one intent, another client's handle is
/// `operation_not_found`, `get_operation` rebuilds the outcome from committed data after an agent restart, from a second
/// connection and with `agent.sqlite` recreated, `fail_with` ends the run with a shared terminal reason or the kind's
/// `fixture_refused`, and `cancel_operation` withdraws a held run through the kind's cancel rule. Its `to_device` leg is
/// W12.7m's.
enum FixtureCommand: CommandTool {
    /// The run's label, how many steps it holds and how it ends.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// A label the outcome repeats.
        let label: OperationCode?
        /// How many steps of 200 ms the run holds.
        let holdSteps: Int64
        /// How the run ends when it should not succeed.
        let failWith: FixtureStepEnding?

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:label:holdSteps:failWith:), .account(\.account),
            Field("label", \.label, doc: "A snake_case label the outcome repeats; `fixture` by default."),
            Field(
                "hold_steps", \.holdSteps, doc: "How many steps of 200 ms the run holds before it ends; none by default.",
                rule: .range(0...FixtureStepCommand.maximumHoldSteps), default: 0),
            Field("fail_with", \.failWith, doc: "How the run ends instead of succeeding: a shared failure or the fixture's own refusal."))
    }

    /// The run's label and the steps it held.
    struct Outcome: ToolOutput, Hashable {
        /// The label.
        let label: OperationCode
        /// The steps held.
        let steps: Int64

        /// The shape.
        static let shape = ObjectShape(
            Outcome.init(label:steps:), Field("label", \.label, doc: "The run's label."), Field("steps", \.steps, doc: "How many steps the run held."))
    }

    /// The label a run without one gets.
    static let defaultLabel = OperationCode("fixture")

    /// The wire name.
    static let name: ToolName = "fixture_command"
    /// The title.
    static let title: StaticString = "Fixture Command"
    /// What the model reads.
    static let description: ToolDescription =
        "Test fixture: starts a durable fixture run that holds a number of steps and ends; check it later with get_operation."
    /// Read and Send.
    static let scope = ScopeRule<Input>.readAndSend
    /// The run acts in `converse`.
    static let actionClass = ActionClass.converse
    /// Each call adds a run.
    static let effect = ToolEffect.command(.adds)

    /// Submits one run.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        let run = FixtureStepCommand(label: (input.label ?? defaultLabel).rawValue, holdSteps: input.holdSteps, failWith: input.failWith)
        return .submit(try context.drafts.prepare(run, in: nil))
    }

    /// The run's label and steps, from the kind's registered success.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        let success = try operation.result(as: FixtureStepCommand.self)
        return Outcome(label: OperationCode(success.label), steps: success.steps)
    }
}

/// The endings a fixture run takes as an argument.
extension FixtureStepEnding: SchemaEnum {}
