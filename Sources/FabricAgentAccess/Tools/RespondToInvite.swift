internal import FabricAccount
internal import FabricCore
internal import FabricMCP
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// `respond_to_invite` (agent access 15.11): accepts or declines a pending invitation with the membership commands the
/// standing bar's Accept and Decline and the notification response router send: accept is `MembershipCommand`
/// `.join(via: [])`, decline `.leave`, both on the room's lane. A conversation the account has no invitation to is
/// refused by the membership gate before anything is planned (`not_in_conversation` for a joined room, and
/// `conversation_not_found` for one the store does not hold as invited), so a repeated call changes nothing (an
/// idempotent `reachesState`). An accepted invitation to a room the grant hides is answered without its ID,
/// `hidden_by_grant: true` (4.10).
enum RespondToInvite: CommandTool {
    /// The conversation and the answer.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The conversation the invitation is to.
        let conversation: ConversationRef
        /// The answer.
        let response: InviteResponse

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:conversation:response:), .account(\.account), .conversation(\.conversation),
            Field("response", \.response, doc: "accept to join, or decline."))
    }

    /// The membership the answer led to.
    struct Outcome: ToolOutput, Hashable {
        /// The conversation; absent when the grant hides it.
        let conversation: RoomId?
        /// `joined` or `declined`.
        let membership: InviteMembership
        /// True when the joined conversation is one the grant hides; absent otherwise.
        let hiddenByGrant: Bool?

        /// The shape.
        static let shape = ObjectShape(
            Outcome.init(conversation:membership:hiddenByGrant:),
            Field("conversation", \.conversation, doc: "The conversation; absent when this app may not see it."),
            Field("membership", \.membership, doc: "joined after accepting, declined after declining."),
            Field("hidden_by_grant", \.hiddenByGrant, doc: "True when the conversation is encrypted and this app may not see encrypted conversations."))
    }

    /// The wire name.
    static let name: ToolName = "respond_to_invite"
    /// The title.
    static let title: StaticString = "Respond to Invite"
    /// What the model reads.
    static let description: ToolDescription =
        "Accept or decline an invitation to a conversation. list_conversations with filter invites shows the invitations waiting. Returns an operation."
    /// Read and Send.
    static let scope = ScopeRule<Input>.readAndSend
    /// The user's own membership.
    static let actionClass = ActionClass.membership
    /// The membership reaches `join` or `leave`.
    static let effect = ToolEffect.command(.reachesState)
    /// The account may accept or decline, as the answer asks, and is invited.
    static let gate = ToolGate<Input>.all([
        .choice(ChoiceGate(\.response, [.accept: .account(.action(.acceptInvite)), .decline: .account(.action(.declineInvite))])),
        .room(.membership([.invited]), at: \.conversation),
    ])

    /// The join or the leave of the invited room.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        let account = try context.reads.account()
        let room = try await account.visibleRoom(input.conversation, in: [.invited])
        let action: MembershipAction =
            switch input.response {
            case .accept: .join(via: [])
            case .decline: .leave
            }
        return .submit(try context.drafts.prepare(MembershipCommand(room: room.id, action: action), in: room))
    }

    /// The membership kind's success names the room and the membership the answer led to.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        let changed = try operation.result(as: MembershipCommand.self)
        switch changed.membership {
        case .join:
            let hidden = try await MembershipAnswer.hidden(changed.room, reads: context.reads)
            return Outcome(conversation: hidden ? nil : changed.room, membership: .joined, hiddenByGrant: hidden ? true : nil)
        case .leave, .ban, .invite, .knock:
            return Outcome(conversation: changed.room, membership: .declined, hiddenByGrant: nil)
        }
    }
}

/// The answer to an invitation (agent access 15.11).
enum InviteResponse: String, SchemaEnum, Hashable {
    /// Join.
    case accept
    /// Leave.
    case decline
}

/// The membership an answer led to (agent access 15.11).
enum InviteMembership: String, SchemaEnum, Hashable {
    /// The account joined.
    case joined
    /// The account declined.
    case declined
}
