internal import FabricCore
internal import FabricMCP
internal import FabricRuntime
internal import FabricStore

/// `list_accounts` (agent access 15.1): the Matrix accounts the calling client's grants cover, each with its ID, kind,
/// state and access, whether encrypted conversations are included, and the tools the account does not offer with the
/// fact that refuses each, read from the same gates the dispatcher checks. Rows being created, retired or logging out
/// are never listed; an account whose store or keys cannot be read now is listed as `unavailable`, never failed.
enum ListAccounts: QueryTool {
    /// No arguments.
    struct Input: ToolInput {
        /// The shape: no fields.
        static let shape = ObjectShape(Input.init)
    }

    /// The accounts.
    struct Output: ToolOutput {
        /// One entry per granted account, in grant order.
        let accounts: [ListedAccount]

        /// The shape.
        static let shape = ObjectShape(Output.init(accounts:), Field("accounts", \.accounts, doc: "The accounts this app may use in Fabric."))
    }

    /// The wire name.
    static let name: ToolName = "list_accounts"
    /// The title.
    static let title: StaticString = "List Accounts"
    /// What the model reads.
    static let description: ToolDescription =
        "List the Matrix accounts this app may use in Fabric, with each account's ID, kind, state and access, and the tools an account does not offer with the reason. Pass an ID as account to other tools when there is more than one."
    /// Read Only.
    static let scope = ScopeRule<Input>.read
    /// Reads Fabric's own records of the accounts.
    static let effect = ToolEffect.readsLocalState

    /// Every granted account the registry lists, with its standing and the catalog's account gates over its facts.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        var accounts: [ListedAccount] = []
        for reads in context.accounts {
            guard let standing = await reads.standing() else {
                continue
            }
            let unavailable = standing.capabilities.map { context.offers.unavailable(on: reads.grant, capabilities: $0) } ?? []
            accounts.append(
                ListedAccount(
                    id: reads.user, displayName: try? await displayName(of: reads, standing: standing), homeserver: reads.user.server, kind: standing.kind,
                    state: standing.state, access: reads.grant.scope == .readAndSend ? .readAndSend : .read,
                    encryptedConversations: reads.grant.rooms == .everyRoom ? .included : .excluded,
                    unavailableTools: unavailable.map { UnavailableTool(tool: $0.tool, fact: FabricSentence($0.fact.text)) }))
        }
        return Output(accounts: accounts)
    }

    /// The display name the account's stored own member events give, when its store can be read.
    private static func displayName(of reads: AccountReads, standing: AccountStanding) async throws(ToolError) -> UntrustedText? {
        guard standing.state == .ready else {
            return nil
        }
        let model = try await reads.read(StoredOwnName.self)
        do throws(StoreFailure) {
            return UntrustedText.nonEmpty(try await model.displayName())
        } catch {
            throw ToolError(store: error)
        }
    }
}

/// One account of `list_accounts`.
struct ListedAccount: ToolOutput, Hashable {
    /// The account's user ID.
    let id: UserId
    /// Its display name as its rooms show it, when known.
    let displayName: UntrustedText?
    /// Its server.
    let homeserver: ServerName
    /// A member's or a guest's account.
    let kind: AccountKindValue
    /// Whether it can be used now.
    let state: AccountState
    /// What the grant lets this app do.
    let access: GrantAccessValue
    /// Whether the grant includes encrypted conversations.
    let encryptedConversations: EncryptedConversationsValue
    /// The tools the account does not offer, with why.
    let unavailableTools: [UnavailableTool]

    /// The shape.
    static let shape = ObjectShape(
        ListedAccount.init(id:displayName:homeserver:kind:state:access:encryptedConversations:unavailableTools:),
        Field("id", \.id, doc: "The account's Matrix ID; pass it as account to other tools."),
        Field("display_name", \.displayName, doc: "The account's display name, when it has one."),
        Field("homeserver", \.homeserver, doc: "The account's server."),
        Field("kind", \.kind, doc: "member for a full account, guest for a guest account."),
        Field("state", \.state, doc: "ready, signed_out, needs_attention, or unavailable while Fabric cannot read it."),
        Field("access", \.access, doc: "read, or read_and_send when this app may also act."),
        Field("encrypted_conversations", \.encryptedConversations, doc: "Whether encrypted conversations are included for this app."),
        Field("unavailable_tools", \.unavailableTools, doc: "The tools this account does not offer, each with the fact that keeps it off."))
}

/// A tool an account does not offer, and why.
struct UnavailableTool: ToolOutput, Hashable {
    /// The tool.
    let tool: ToolName
    /// The fact (`account:guest`, `capability:m.set_displayname`).
    let fact: FabricSentence

    /// The shape.
    static let shape = ObjectShape(
        UnavailableTool.init(tool:fact:), Field("tool", \.tool, doc: "The tool's name."),
        Field("fact", \.fact, doc: "Why it is not offered, as a fact such as account:guest."))
}

/// What a grant lets a client do.
enum GrantAccessValue: String, SchemaEnumValue {
    /// Read Only.
    case read
    /// Read and Send.
    case readAndSend = "read_and_send"
}

/// Whether a grant includes encrypted conversations (4.10).
enum EncryptedConversationsValue: String, SchemaEnumValue {
    /// Included.
    case included
    /// Left out.
    case excluded
}
