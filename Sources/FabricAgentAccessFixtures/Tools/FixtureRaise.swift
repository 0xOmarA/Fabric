internal import FabricAgentAccess
internal import FabricCore
internal import FabricMCP
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// `fixture_raise {act, misclassed}` (agent access 7, 7.5): a query tool whose scope rule raises to Read and Send in
/// class `converse` when `act` is true. With `act` it submits one `fixture.access.step` run of one step through
/// `context.raised`; with `act` and `misclassed` it hands `context.raised` a `MembershipCommand` kick instead, which the
/// gateway refuses as `internal_fault` before an inbox row or a step row exists, whatever the grant (4.2 rule 6).
/// Without `act` it reads nothing and submits nothing. Both grants list it.
enum FixtureRaise: QueryTool {
    /// Whether to act, and whether to act out of class.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// Whether the call submits a run.
        let act: Bool
        /// Whether the submission is a kick instead, out of the raising rule's class.
        let misclassed: Bool

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:act:misclassed:), .account(\.account),
            Field("act", \.act, doc: "Whether to start a fixture run, which needs Read and Send.", default: false),
            Field("misclassed", \.misclassed, doc: "Whether to submit a change of another class instead.", default: false))
    }

    /// Whether a run was submitted.
    struct Output: ToolOutput, Hashable {
        /// Whether the call submitted a run.
        let acted: Bool

        /// The shape.
        static let shape = ObjectShape(Output.init(acted:), Field("acted", \.acted, doc: "Whether the call started a fixture run."))
    }

    /// The wire name.
    static let name: ToolName = "fixture_raise"
    /// The title.
    static let title: StaticString = "Fixture Raise"
    /// What the model reads.
    static let description: ToolDescription = "Test fixture: reads, or with act starts a fixture run, which needs Read and Send."
    /// Read Only, raised to Read and Send in `converse` by `act`.
    static let scope = ScopeRule<Input>.read.raising(to: .readAndSend, when: \.act, effect: .adds, class: .converse)
    /// Reads nothing but its arguments.
    static let effect = ToolEffect.readsLocalState

    /// Submits a one-step run, or the misclassed kick, through the raised context when `act` is true.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        guard input.act else {
            return Output(acted: false)
        }
        guard let raised = context.raised else {
            throw .internalFault(FaultReference.logged("fixture_raise acted without its raised context"))
        }
        if input.misclassed {
            let account = try context.account()
            _ = try await raised.submit(try kick(of: account.user), in: nil)
        } else {
            _ = try await raised.submit(FixtureStepCommand(label: "raised", holdSteps: 1, failWith: nil), in: nil)
        }
        return Output(acted: true)
    }

    /// A kick of `user` from a room nobody joined: the gateway refuses its class before anything is stored.
    private static func kick(of user: UserId) throws(ToolError) -> MembershipCommand {
        do {
            return MembershipCommand(room: try RoomId("!fixture-raise:fabric.invalid"), action: .kick(user))
        } catch {
            throw .internalFault(FaultReference.logged("fixture_raise's room did not parse"))
        }
    }
}
