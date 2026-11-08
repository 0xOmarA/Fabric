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

/// The accounts a call acted under, in account order.
struct ActedAccounts: ToolOutput {
    /// The accounts.
    let accounts: [AccountRef]
    /// The shape.
    static let shape = ObjectShape(ActedAccounts.init(accounts:), Field("accounts", \.accounts, doc: "The accounts."))
}

/// A tool with no account field whose account gate needs display names: it acts under every account that offers it.
enum DisplayNameAccounts: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = ActedAccounts
    static let name: ToolName = "display_name_accounts"
    static let title: StaticString = "Display Name Accounts"
    static let description: ToolDescription = "Answers the accounts the call acted under, for the framework tests."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.readsLocalState
    static let gate: ToolGate<Input> = .account(.action(.setDisplayName))

    /// The accounts.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: context.accounts.map { AccountRef($0.user) })
    }
}

/// A tool with no account field and no gate: it needs no account fact, so it acts under every account whose grant holds
/// its scope.
enum GrantedAccounts: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = ActedAccounts
    static let name: ToolName = "granted_accounts"
    static let title: StaticString = "Granted Accounts"
    static let description: ToolDescription = "Answers the accounts the call acted under, for the framework tests."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.readsLocalState

    /// The accounts.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: context.accounts.map { AccountRef($0.user) })
    }
}

/// A tool with no account field whose display-name gate applies only when `checked` is true, so listing offers it on
/// every account and the call checks the gate under each account it acts under.
enum CheckedAccounts: QueryTool {
    /// Arguments.
    struct Input: ToolInput {
        /// Whether the display-name gate applies.
        let checked: Bool
        /// The shape.
        static let shape = ObjectShape(Input.init(checked:), Field("checked", \.checked, doc: "Apply the gate.", default: false))
    }

    typealias Output = ActedAccounts
    static let name: ToolName = "checked_accounts"
    static let title: StaticString = "Checked Accounts"
    static let description: ToolDescription = "Answers the accounts the call acted under, for the framework tests."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.readsLocalState
    static let gate: ToolGate<Input> = .when(\.checked, .account(.action(.setDisplayName)))

    /// The accounts.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: context.accounts.map { AccountRef($0.user) })
    }
}

/// Holds calls inside their bodies until the test releases them, keyed so concurrent tests never share a latch.
actor CallLatches {
    /// The one registry.
    static let shared = CallLatches()

    /// Calls held per key.
    private var held: [Int64: [CheckedContinuation<Void, Never>]] = [:]
    /// Waiters for a number of held calls per key.
    private var watchers: [Int64: [(count: Int, resume: CheckedContinuation<Void, Never>)]] = [:]

    /// Suspends the calling body until `release(_:)`.
    func arrive(_ key: Int64) async {
        await withCheckedContinuation { continuation in
            held[key, default: []].append(continuation)
            let count = held[key, default: []].count
            let ready = watchers[key, default: []].filter { $0.count <= count }
            watchers[key] = watchers[key, default: []].filter { $0.count > count }
            ready.forEach { $0.resume.resume() }
        }
    }

    /// Returns once `count` calls are held under `key`.
    func held(_ count: Int, under key: Int64) async {
        guard held[key, default: []].count < count else {
            return
        }
        await withCheckedContinuation { continuation in
            watchers[key, default: []].append((count: count, resume: continuation))
        }
    }

    /// Lets every call held under `key` finish.
    func release(_ key: Int64) {
        held.removeValue(forKey: key)?.forEach { $0.resume() }
    }
}

/// A tool whose body waits on `CallLatches` under its `key`, so a test can hold calls in flight.
enum HeldCall: QueryTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The latch key.
        let key: Int64
        /// The shape.
        static let shape = ObjectShape(Input.init(key:), Field("key", \.key, doc: "The latch key."))
    }

    typealias Output = NoArguments.Output
    static let name: ToolName = "held_call"
    static let title: StaticString = "Held Call"
    static let description: ToolDescription = "Waits until the test releases it."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.readsLocalState

    /// Waits for the release.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        await CallLatches.shared.arrive(input.key)
        return Output(accounts: Int64(context.accounts.count))
    }
}

/// A waiting tool (its effect is `.waits`) whose body holds on `CallLatches` under its `key`, standing in for a pending
/// `wait_for_events` so a test can hold waits while other calls run.
enum HeldWait: QueryTool {
    /// Arguments.
    typealias Input = HeldCall.Input
    typealias Output = NoArguments.Output
    static let name: ToolName = "held_wait"
    static let title: StaticString = "Held Wait"
    static let description: ToolDescription = "Waits until the test releases it, as a pending wait."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.waits

    /// Waits for the release.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        await CallLatches.shared.arrive(input.key)
        return Output(accounts: Int64(context.accounts.count))
    }
}
