internal import FabricAgentAccess
internal import FabricCore
internal import FabricMCP
internal import FabricSearch

/// `fixture_whoami {account?, from_server?}` (agent access 7, 7.8): answers the account the framework resolved for the
/// call, so the shared `account` field's resolution (optional with one granted account, `account_required` with
/// several, `account_not_found` for one the client has no grant on) runs end to end before a real tool needs it. With
/// `from_server` it also answers the account's display name as its server holds it, read through `DirectoryReads`
/// (6.2), so the framework's directory path is proven in every ownership state before a real tool uses it: through the
/// newest episode's sender, waiting for the demanded episode's in `serving(.onDemand)`, and answering
/// `waiting_for_owner` when the 8-second deadline passes while it waits for an owner.
enum FixtureWhoami: QueryTool {
    /// The account, and whether to read its profile from the server.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// Whether to read the account's profile from its server; false when absent.
        let fromServer: Bool?

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:fromServer:), .account(\.account),
            Field("from_server", \.fromServer, doc: "Also read the account's display name from its server."))
    }

    /// The resolved account, and its display name when the server was asked.
    struct Output: ToolOutput {
        /// The account's user ID.
        let account: UserId
        /// The display name the server holds, when `from_server` asked for it and the account has one.
        let displayName: UntrustedText?

        /// The shape.
        static let shape = ObjectShape(
            Output.init(account:displayName:), Field("account", \.account, doc: "The account the call acted as, by its user ID."),
            Field("display_name", \.displayName, doc: "The account's display name as its server holds it; absent unless from_server, or when it has none."))
    }

    /// The wire name.
    static let name: ToolName = "fixture_whoami"
    /// The title.
    static let title: StaticString = "Fixture Who Am I"
    /// What the model reads.
    static let description: ToolDescription =
        "Test fixture: answers which account the call acted as, and with from_server its display name as its server holds it."
    /// Read Only.
    static let scope = ScopeRule<Input>.read
    /// Reads the grant the call resolved, and with `from_server` the account's profile from its server.
    static let effect = ToolEffect.reads
    /// A homeserver read.
    static let rate = AccessRateClass.homeserverRead
    /// A homeserver read.
    static let latency = LatencyClass.homeserverRead
    /// A directory lookup's bound (6.2).
    static let deadline = ToolDeadline.seconds(8)

    /// The user of the account the dispatcher resolved, and with `from_server` its display name from the server: a
    /// server that answers with a failure maps by its class, one that never answers is `server_unreachable`.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        let account = try context.account()
        guard input.fromServer == true else {
            return Output(account: account.user, displayName: nil)
        }
        switch try await context.directory().profile(of: account.user) {
        case .found(let name): return Output(account: account.user, displayName: UntrustedText.nonEmpty(name))
        case .notFound: throw .personNotFound
        case .failed(let failure): throw ToolError(failureClass: failure, server: account.user.server)
        case .cancelled: throw .serverUnreachable(account.user.server)
        }
    }
}
