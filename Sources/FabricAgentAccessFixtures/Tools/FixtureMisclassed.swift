internal import FabricAgentAccess
internal import FabricCore
internal import FabricMCP
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// `fixture_misclassed {conversation, person}` (agent access 7, 7.4, 4.2 rule 1): a command tool that declares class
/// `membership` and plans `MembershipCommand(.kick(person))`, whose value acts in `moderation`. `CommandGateway` refuses
/// the plan as `internal_fault` before an inbox row or a step row exists, whatever the grant, so a tool whose
/// declaration under-states what its plan does can never act (AA-T10's system twin).
enum FixtureMisclassed: CommandTool {
    /// The conversation and the person the kick names.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The conversation.
        let conversation: ConversationRef
        /// The person the planned kick names.
        let person: UserId

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:conversation:person:), .account(\.account), .conversation(\.conversation),
            Field("person", \.person, doc: "The person the planned command names."))
    }

    /// Never produced: the gateway refuses every plan.
    struct Outcome: ToolOutput, Hashable {
        /// The shape.
        static let shape = ObjectShape(Outcome.init)
    }

    /// The wire name.
    static let name: ToolName = "fixture_misclassed"
    /// The title.
    static let title: StaticString = "Fixture Misclassed"
    /// What the model reads.
    static let description: ToolDescription =
        "Test fixture: declares that it changes memberships but plans a removal from a conversation, which Fabric refuses."
    /// Read and Send.
    static let scope = ScopeRule<Input>.readAndSend
    /// Declared as a membership change; its plan is moderation.
    static let actionClass = ActionClass.membership
    /// A membership changes.
    static let effect = ToolEffect.command(.reachesState)
    /// It removes a member; the gateway refuses its class before anything is submitted.
    static let othersSee: Set<VisibleEffect> = [.changesMembership]
    /// Only in a conversation the account has joined.
    static let gate = ToolGate<Input>.room(.membership([.joined]), at: \.conversation)

    /// The kick, submitted directly, which the gateway refuses.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        let room = try await context.reads.account().visibleRoom(input.conversation, in: [.joined])
        return .submit(try context.drafts.prepare(MembershipCommand(room: room.id, action: .kick(input.person)), in: room))
    }

    /// Never reached: nothing it plans is submitted.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        throw .internalFault(FaultReference.logged("fixture_misclassed's plan was submitted"))
    }
}
