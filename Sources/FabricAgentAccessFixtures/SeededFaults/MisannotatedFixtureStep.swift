internal import FabricAgentAccess
internal import FabricMCP
internal import FabricWork

/// `fixture_step` as `--seeded-fault wrong-annotation` serves it (agent access 17.5, AA-G4's seeded fault): every
/// declaration and the plan are `FixtureStep`'s, its rate class too, but its effect is `reachesState`, so its listed
/// hints say a second identical call changes nothing while each call adds a message after its own step.
enum MisannotatedFixtureStep: CommandTool {
    /// `FixtureStep`'s input.
    typealias Input = FixtureStep.Input
    /// `FixtureStep`'s outcome.
    typealias Outcome = FixtureStep.Outcome
    /// The operation report of the outcome.
    typealias Output = OperationReport<FixtureStep.Outcome>

    /// The wire name, `FixtureStep`'s.
    static let name: ToolName = FixtureStep.name
    /// The title, `FixtureStep`'s.
    static let title: StaticString = "Fixture Step"
    /// What the model reads, `FixtureStep`'s.
    static let description: ToolDescription =
        "Test fixture: asks the user in Fabric before sending a fixed message to a conversation, and sends it once allowed."
    /// Read and Send.
    static let scope = FixtureStep.scope
    /// It sends a message.
    static let actionClass = FixtureStep.actionClass
    /// The fault: a message is added, and the declaration says a state is reached.
    static let effect = ToolEffect.command(.reachesState)
    /// `FixtureStep`'s gate.
    static let gate = FixtureStep.gate
    /// `FixtureStep`'s rate class, so only the hints differ.
    static let rate = FixtureStep.rate

    /// `FixtureStep`'s plan.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        try await FixtureStep.plan(input, context)
    }

    /// `FixtureStep`'s outcome.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        try await FixtureStep.outcome(of: operation, context)
    }
}
