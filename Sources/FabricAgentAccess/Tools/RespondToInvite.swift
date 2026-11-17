internal import FabricAccount
internal import FabricCore
internal import FabricMCP
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// `respond_to_invite` (agent access 15.11): accepts or declines a pending invitation with the membership commands the
/// standing bar's Accept and Decline and the notification response router send: accept is `MembershipCommand`
/// `.join(via: [])`, decline `.leave`, both on the room's lane and each marked as answering the invitation. A
/// conversation the store holds with no pending invitation (joined, knocked, banned, or left: an invitation the user
/// declined in Fabric, or one its sender withdrew), each of which the grant's resolver names, is `no_pending_invite`
/// from the gate before anything is planned, and one it does not hold, or one the grant hides, `conversation_not_found`,
/// so a repeated call changes nothing (an idempotent `reachesState`).
/// Accept waits for the user's Allow in the `joining` step (`JoiningStep`) unless the grant turned off both "Ask before
/// answering invitations" and "Ask before joining conversations"; decline waits in the `decline_invitation` step
/// (`DeclineInvitationStep`) unless it turned off "Ask before answering invitations". Nothing reaches the server before
/// Allow. A refused answer leaves the room's lane, and a decline the server answers
/// `M_NOT_FOUND` or `M_UNKNOWN`, or an acceptance it answers `M_FORBIDDEN`, dismisses the invitation locally
/// (`AgentCommandFailures`, DC 9.2): the operation ends `failed` and the invitation leaves the user's list. An accepted
/// invitation to a room the grant hides is answered without its ID, `hidden_by_grant: true` (4.10).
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
    /// An invitation accepted or declined.
    static let othersSee: Set<VisibleEffect> = [.acceptsInvitation, .declinesInvitation]
    /// Answering an invitation; joining.
    static let asksAbout: Set<AskKind> = [.invitations, .joining]
    /// The account may accept or decline, as the answer asks, and is invited.
    static let gate = ToolGate<Input>.all([
        .choice(ChoiceGate(\.response, [.accept: .account(.action(.acceptInvite)), .decline: .account(.action(.declineInvite))])),
        .room(.pendingInvite, at: \.conversation),
    ])

    /// The leave of the invited room, or its join, after the `joining` step when the grant asks for it.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        let account = try context.reads.account()
        let room = try await account.visibleRoom(input.conversation, in: [.invited])
        switch input.response {
        case .decline:
            let leave = try context.drafts.prepare(MembershipCommand(room: room.id, action: .leave, answersInvitation: true), in: room)
            guard account.grant.asks.asks(.invitations) else {
                return .submit(leave)
            }
            return .afterFabricStep(
                try DeclineInvitationStep.step(room: room.id, invitedBy: try await JoiningStep.inviter(of: room.id, account: account)), leave)
        case .accept:
            let join = try context.drafts.prepare(MembershipCommand(room: room.id, action: .join(via: []), answersInvitation: true), in: room)
            guard account.grant.asks.asks(.newPeople, .invitations, .joining) else {
                return .submit(join)
            }
            return .afterFabricStep(try JoiningStep.step(room: room.id, invitedBy: try await JoiningStep.inviter(of: room.id, account: account)), join)
        }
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
