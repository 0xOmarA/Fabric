internal import FabricAccount
internal import FabricAgentAccess
internal import FabricMCP

/// `fixture_gated {gate}` (agent access 7, 7.9): one choice gate per `AccountGate` case as built, so each account gate's
/// evaluation, listing (absent where no case holds), `list_changed` at a flip and call-time refusal run before a real
/// tool declares it. `AccountGate` has one case today, `.action`, which the fixture declares as
/// `.action(.searchUsers)`: an action a guest account lacks, so the guest witness makes it false. The cases AA 7.9
/// names beside it (a profile field, a spec version, an unstable feature, a capability, the authentication API) are
/// not `AccountGate` cases as built (`AccountCapabilities` folds them into the action's availability, CR-W12-110), and
/// each new case comes with its value here (AA-T16). It reads nothing and answers the gate that held.
enum FixtureGated: QueryTool {
    /// The gate case.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The gate case.
        let gate: FixtureAccountGate

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:gate:), .account(\.account), Field("gate", \.gate, doc: "The account fact the call is gated on."))
    }

    /// The gate that held.
    struct Output: ToolOutput {
        /// The gate case.
        let gate: FixtureAccountGate

        /// The shape.
        static let shape = ObjectShape(Output.init(gate:), Field("gate", \.gate, doc: "The fact that held."))
    }

    /// The wire name.
    static let name: ToolName = "fixture_gated"
    /// The title.
    static let title: StaticString = "Fixture Gated"
    /// What the model reads.
    static let description: ToolDescription = "Test fixture: answers which account fact allowed the call."
    /// Read Only.
    static let scope = ScopeRule<Input>.read
    /// Reads nothing but its arguments.
    static let effect = ToolEffect.readsLocalState
    /// One account gate per case.
    static let gate = ToolGate<Input>.choice(ChoiceGate(\.gate, [.action: .account(.action(.searchUsers))]))

    /// The gate the dispatcher checked.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(gate: input.gate)
    }
}

/// The gate cases of `fixture_gated` (agent access 7.9): one per `AccountGate` case as built.
enum FixtureAccountGate: String, SchemaEnum, Hashable {
    /// `.action(.searchUsers)`.
    case action
}
