package import FabricAgentAccess
internal import FabricMCP
internal import FabricWork

/// The fixtures' part of 17.5's seeded faults (agent access 17.5; W12.7i, W12.7s to W12.7y add theirs): a fault a test
/// host switches on with `--seeded-fault`, so each generic test is shown failing on the mistake it claims to catch. A
/// fault lives only here and in the test host; nothing the agent or the app links can switch one on.
package enum FixtureFault: Sendable, Hashable, CaseIterable {
    /// AA-G4's wrong annotation: `fixture_step` declared as reaching a state, so the listing calls it idempotent, while
    /// each call still asks in Fabric and adds a message.
    case wrongAnnotation
}

extension FixtureCatalog {
    /// `entries` (production's and the fixtures', as the host serves them) with `fault` switched on: the entry it
    /// changes replaced by its faulty twin, in the same place, every other entry as it is.
    package static func seeding(_ fault: FixtureFault, into entries: [AccessCatalogEntry]) -> [AccessCatalogEntry] {
        switch fault {
        case .wrongAnnotation:
            entries.map { entry in
                guard case .tool(let tool) = entry, tool.descriptor.name == FixtureStep.name else {
                    return entry
                }
                return .tool(MisannotatedFixtureStep.self)
            }
        }
    }
}

/// `fixture_step` with the wrong annotation (17.5's seeded fault for AA-G4): every declaration and the plan are
/// `FixtureStep`'s, its rate class too, but its effect is `reachesState`, so its listed hints say a second identical
/// call changes nothing while each call adds a message after its own step.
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
