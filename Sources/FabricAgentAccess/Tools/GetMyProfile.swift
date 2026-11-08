internal import FabricAccount
internal import FabricCore
internal import FabricMCP
internal import FabricSearch
internal import FabricStore

/// `get_my_profile` (agent access 15.12): the account's own profile as its server answers it (`GET /profile`), falling
/// back to the name the account's stored rooms show when the server does not answer, with the device on this Mac and
/// whether the server lets the user change the display name (the gate `set_display_name` is offered under). No display
/// name is an absent field, never an empty string.
enum GetMyProfile: QueryTool {
    /// The account.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?

        /// The shape.
        static let shape = ObjectShape(Input.init(account:), .account(\.account))
    }

    /// The profile.
    struct Output: ToolOutput {
        /// The account's user ID.
        let userID: UserId
        /// Its display name, when it has one.
        let displayName: UntrustedText?
        /// The device on this Mac.
        let deviceID: DeviceId?
        /// The account's server.
        let homeserver: ServerName
        /// Whether the server lets the user change the display name.
        let displayNameEditable: Bool
        /// Why it cannot, when it cannot.
        let editableFact: FabricSentence?
        /// Whether the name came from the server or from the stored rooms.
        let source: ProfileSource

        /// The shape.
        static let shape = ObjectShape(
            Output.init(userID:displayName:deviceID:homeserver:displayNameEditable:editableFact:source:),
            Field("user_id", \.userID, doc: "The account's Matrix ID."),
            Field("display_name", \.displayName, doc: "The display name, absent when the account has none."),
            Field("device_id", \.deviceID, doc: "Fabric's device for this account on this Mac."),
            Field("homeserver", \.homeserver, doc: "The account's server."),
            Field("display_name_editable", \.displayNameEditable, doc: "Whether the server lets you change the display name."),
            Field("editable_fact", \.editableFact, doc: "Why the display name cannot be changed, as a fact such as capability:m.set_displayname."),
            Field("source", \.source, doc: "server when the server answered, stored when the name is the one Fabric last saw."))
    }

    /// The wire name.
    static let name: ToolName = "get_my_profile"
    /// The title.
    static let title: StaticString = "Get My Profile"
    /// What the model reads.
    static let description: ToolDescription =
        "Get the user's own profile for an account: display name and Matrix ID, the device on this Mac, and whether the server lets you change the display name."
    /// Read Only.
    static let scope = ScopeRule<Input>.read
    /// Reads the profile from the server.
    static let effect = ToolEffect.reads
    /// A homeserver read.
    static let rate = AccessRateClass.homeserverRead
    /// A homeserver read.
    static let latency = LatencyClass.homeserverRead

    /// The server's profile, or the stored name when the server does not answer.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        let account = try context.account()
        let standing = await account.standing()
        let editable: GateVerdict = standing?.capabilities.map { AccountGate.action(.setDisplayName).verdict($0) } ?? .fails(.factsUnknown(GateFact(text: "account:unknown")))
        let fact: FabricSentence?
        switch editable {
        case .holds: fact = nil
        case .fails(let failure): fact = FabricSentence(failure.fact.text)
        }
        let answered: ProfileLookup
        do throws(ToolError) {
            answered = try await account.directory().profile(of: account.user)
        } catch {
            answered = .cancelled
        }
        let name: UntrustedText?
        let source: ProfileSource
        if case .found(let displayName) = answered {
            name = UntrustedText.nonEmpty(displayName)
            source = .server
        } else {
            let stored = try await account.read(StoredOwnName.self)
            do throws(StoreFailure) {
                name = UntrustedText.nonEmpty(try await stored.displayName())
            } catch {
                throw ToolError(store: error)
            }
            source = .stored
        }
        return Output(
            userID: account.user, displayName: name, deviceID: standing?.device, homeserver: account.user.server, displayNameEditable: fact == nil,
            editableFact: fact, source: source)
    }
}

/// Where `get_my_profile`'s name came from.
enum ProfileSource: String, SchemaEnumValue {
    /// The server answered.
    case server
    /// The server did not; the name is the one the stored rooms show.
    case stored
}
