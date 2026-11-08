internal import FabricAgentAccess
internal import FabricCore
internal import FabricMCP

/// `fixture_whoami {account?}` (agent access 7, 7.8): answers the account the framework resolved for the call, so the
/// shared `account` field's resolution (optional with one granted account, `account_required` with several,
/// `account_not_found` for one the client has no grant on) runs end to end before a real tool needs it. As built it
/// reads no profile from the server: `from_server` waits for the directory reads the seam does not vend yet
/// (CR-W12-110).
enum FixtureWhoami: QueryTool {
    /// The account.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?

        /// The shape.
        static let shape = ObjectShape(Input.init(account:), .account(\.account))
    }

    /// The resolved account.
    struct Output: ToolOutput {
        /// The account's user ID.
        let account: UserId

        /// The shape.
        static let shape = ObjectShape(Output.init(account:), Field("account", \.account, doc: "The account the call acted as, by its user ID."))
    }

    /// The wire name.
    static let name: ToolName = "fixture_whoami"
    /// The title.
    static let title: StaticString = "Fixture Who Am I"
    /// What the model reads.
    static let description: ToolDescription = "Test fixture: answers which account the call acted as."
    /// Read Only.
    static let scope = ScopeRule<Input>.read
    /// Reads the grant the call resolved.
    static let effect = ToolEffect.readsLocalState

    /// The user of the account the dispatcher resolved.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(account: try context.account().user)
    }
}
