import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricMCP
import FabricRuntime
import FabricWork

/// A tool with an account field and a bounded name: answers the name's length, so a test sees the decoded input.
enum NameLength: QueryTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// A name of 1 to 16 characters.
        let name: NameText
        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:name:), .account(\.account), Field("name", \.name, doc: "A name.", rule: .length(1...16)))
    }

    /// The result.
    struct Output: ToolOutput {
        /// The name's length.
        let length: Int64
        /// The account the call resolved.
        let account: AccountRef
        /// The shape.
        static let shape = ObjectShape(
            Output.init(length:account:), Field("length", \.length, doc: "The length."),
            Field("account", \.account, doc: "The account."))
    }

    static let name: ToolName = "name_length"
    static let title: StaticString = "Name Length"
    static let description: ToolDescription = "Answers the length of a name, for the framework tests."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.readsLocalState

    /// The length and the resolved account.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(length: Int64(input.name.scalarCount), account: AccountRef(try context.account().user))
    }
}

/// A room-gated tool with a raising argument: the account must be allowed to set its display name, alice must have
/// joined the room and be able to send `m.room.name`, and `mark_as_read` raises the scope to Read and Send in class
/// `converse`. Answers the room the gate resolved.
enum GatedRoomRead: QueryTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// The conversation.
        let conversation: ConversationRef
        /// Whether to publish a read receipt.
        let markAsRead: Bool
        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:conversation:markAsRead:), .account(\.account), .conversation(\.conversation),
            Field("mark_as_read", \.markAsRead, doc: "Publish a read receipt.", default: false))
    }

    /// The result.
    struct Output: ToolOutput {
        /// The room the gate resolved.
        let room: RoomId
        /// The shape.
        static let shape = ObjectShape(Output.init(room:), Field("room", \.room, doc: "The room."))
    }

    static let name: ToolName = "gated_room_read"
    static let title: StaticString = "Gated Room Read"
    static let description: ToolDescription = "Answers the room its gates resolved, for the framework tests."
    static let scope = ScopeRule<Input>.read.raising(to: .readAndSend, when: \.markAsRead, effect: .reachesState, class: .converse)
    static let effect = ToolEffect.reads
    static let gate: ToolGate<Input> = .all([
        .account(.action(.setDisplayName)),
        .room(.membership([.joined]), at: \.conversation),
        .room(.sendState(try! EventType("m.room.name")), at: \.conversation),
    ])

    /// The gated room.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(room: try context.gatedRoom(\Input.conversation).room)
    }
}

/// A tool with no arguments, the empty input of 5.2.
enum NoArguments: QueryTool {
    /// No arguments.
    struct Input: ToolInput {
        /// The shape.
        static let shape = ObjectShape(Input.init)
    }

    /// The number of accounts the call covers.
    struct Output: ToolOutput {
        /// The count.
        let accounts: Int64
        /// The shape.
        static let shape = ObjectShape(Output.init(accounts:), Field("accounts", \.accounts, doc: "The count."))
    }

    static let name: ToolName = "no_arguments"
    static let title: StaticString = "No Arguments"
    static let description: ToolDescription = "Answers how many accounts the call covers."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.readsLocalState

    /// The count.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: Int64(context.accounts.count))
    }
}
