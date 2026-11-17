internal import FabricAccount
internal import FabricCore
internal import FabricMCP
internal import FabricSearch
internal import FabricStore
internal import FabricSync

/// `search_people` (agent access 15.7): people matching a name or a Matrix ID, the account's own contacts first (only
/// people sharing a conversation the grant shows, `SharedPeople`, 4.10), then
/// the server's user directory, and a typed full ID through its profile even when the directory omits it, as the
/// interface's people search merges them; each with the direct chat the account already has with them, left out when
/// the grant hides that chat (4.10). `limited` says more people matched than `limit` returned, or the server's
/// directory could not be read, so only the local people and a typed ID answered.
enum SearchPeople: QueryTool {
    /// The search.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// A name or a Matrix ID.
        let query: SearchText
        /// The most people to return.
        let limit: Int64

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:query:limit:), .account(\.account),
            Field("query", \.query, doc: "A name or a Matrix ID; it is sent to the user's server.", rule: .length(1...200)),
            Field("limit", \.limit, doc: "The most people to return.", rule: .range(1...50), default: 10))
    }

    /// The people found.
    struct Output: ToolOutput {
        /// The people, best first.
        let people: [FoundPerson]
        /// Whether more matched than were returned, or the server's directory could not be read.
        let limited: Bool

        /// The shape.
        static let shape = ObjectShape(
            Output.init(people:limited:), Field("people", \.people, doc: "The people found, best first."),
            Field("limited", \.limited, doc: "Whether more people matched than were returned, or the server's directory could not be searched."))
    }

    /// The wire name.
    static let name: ToolName = "search_people"
    /// The title.
    static let title: StaticString = "Search People"
    /// What the model reads.
    static let description: ToolDescription =
        "Find people by name or Matrix ID among the user's contacts and in the server's user directory. Each result says whether there is already a direct chat. The search text is sent to the user's server. With Read Only access, a Matrix ID on another server is looked up only for someone the user already shares a conversation with. Use message_person to message someone."
    /// Read Only.
    static let scope = ScopeRule<Input>.read
    /// Reads people from the open Matrix world.
    static let effect = ToolEffect.reads
    /// A guest cannot search the user directory.
    static let gate = ToolGate<Input>.account(.action(.searchUsers))
    /// A homeserver read.
    static let rate = AccessRateClass.homeserverRead
    /// A homeserver read.
    static let latency = LatencyClass.homeserverRead

    /// The merged search, cut to `limit`, each person with the visible direct chat.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        let account = try context.account()
        let shared = try await account.read(SharedPeople.self)
        let contacts = PeopleContacts { people throws(StoreFailure) in try await shared.sharing(people) }
        let result = try await account.directory().people(matching: input.query.userText, contacts: contacts)
        let chats = try await account.read(DirectChatReads.self)
        var people: [FoundPerson] = []
        for person in result.people.prefix(Int(input.limit)) {
            let chat: RoomId?
            do throws(StoreFailure) {
                chat = try await chats.chat(with: person.user)
            } catch {
                throw ToolError(store: error)
            }
            let source: PersonSourceValue =
                switch person.source {
                case .local, .localAndDirectory: .contact
                case .directory: .directory
                case .profile: .exactID
                }
            people.append(FoundPerson(person: person.user, name: UntrustedText.nonEmpty(person.displayName), source: source, directConversation: chat))
        }
        return Output(people: people, limited: result.serverFailure != nil || result.people.count > people.count)
    }
}

/// One person `search_people` found.
struct FoundPerson: ToolOutput, Hashable {
    /// The person.
    let person: UserId
    /// Their display name, when known.
    let name: UntrustedText?
    /// Where they were found.
    let source: PersonSourceValue
    /// The direct chat the account already has with them.
    let directConversation: RoomId?

    /// The shape.
    static let shape = ObjectShape(
        FoundPerson.init(person:name:source:directConversation:), Field("person", \.person, doc: "The person's Matrix ID."),
        Field("name", \.name, doc: "Their display name, for reading only."),
        Field("source", \.source, doc: "contact (shares a conversation), directory (the server's user directory) or exact_id (the ID you typed)."),
        Field("direct_conversation", \.directConversation, doc: "The direct chat you already have with them, when there is one."))
}

/// Where a person was found.
enum PersonSourceValue: String, SchemaEnumValue {
    /// One of the account's own people.
    case contact
    /// The server's user directory.
    case directory
    /// The full ID the query named.
    case exactID = "exact_id"
}
