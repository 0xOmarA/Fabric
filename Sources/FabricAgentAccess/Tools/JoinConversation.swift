internal import FabricAccount
internal import FabricCore
internal import FabricMCP
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// `join_conversation` (agent access 15.10): joins a conversation by room ID or alias with the membership command the
/// interface's join sends (`MembershipCommand` `.join(via:)`), accepting a pending invitation as a join does. Nothing is
/// asked of any server before the person's Allow (the review of programs and links, 2026-11-17, row 6): an alias that a
/// room the store holds publishes names that room (`HeldRoomAddresses`), joined by its ID through the alias's server
/// when the call names none; any other alias is joined by the alias itself after the Allow (`JoinAddressCommand`,
/// `POST /join/{roomAlias}`, which the server resolves as it joins), and the step says Fabric has not looked it up. A
/// conversation already joined is `alreadyDone` with no request and no step, so a
/// repeated call changes nothing (an idempotent `reachesState`). The join waits for the user's Allow in the `joining`
/// step (`JoiningStep`), and nothing reaches the server before it, unless the grant turned off "Ask before joining
/// conversations" (and, for a room the user is invited to, also "Ask before answering invitations").
/// The operation succeeds once the store shows the user joined; a ban ends `failed` with the kind's `not_permitted`,
/// and the refused join leaves the room's lane (`AgentCommandFailures`). A join of a room the user holds an invitation to
/// answers it (`MembershipCommand.answersInvitation`), so a refusal that says the invitation was withdrawn ends
/// `invitation_gone` and dismisses it. A joined room the grant hides (encrypted, with
/// encrypted conversations excluded, 4.10) is answered without its ID, `hidden_by_grant: true`.
enum JoinConversation: CommandTool {
    /// The conversation and the servers to join through.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The conversation, by room ID or alias.
        let conversation: ConversationRef
        /// Up to three servers to join through.
        let via: [ServerName]

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:conversation:via:), .account(\.account), .conversation(\.conversation),
            Field("via", \.via, doc: "Up to three servers to join through, for a room on another server.", rule: .count(0...3), default: []))
    }

    /// The conversation joined.
    struct Outcome: ToolOutput, Hashable {
        /// The conversation; absent when the grant hides it.
        let conversation: RoomId?
        /// Always `joined`.
        let membership: JoinedMembership
        /// True when the joined conversation is one the grant hides; absent otherwise.
        let hiddenByGrant: Bool?

        /// The shape.
        static let shape = ObjectShape(
            Outcome.init(conversation:membership:hiddenByGrant:),
            Field("conversation", \.conversation, doc: "The conversation joined; absent when this app may not see it."),
            Field("membership", \.membership, doc: "The account's membership now."),
            Field("hidden_by_grant", \.hiddenByGrant, doc: "True when the conversation is encrypted and this app may not see encrypted conversations."))
    }

    /// The wire name.
    static let name: ToolName = "join_conversation"
    /// The title.
    static let title: StaticString = "Join Conversation"
    /// What the model reads.
    static let description: ToolDescription =
        "Join a conversation by room ID or alias (#name:server). If you were invited, this accepts the invitation. via lists up to three servers to join through when the room is on another server. Returns an operation."
    /// Read and Send.
    static let scope = ScopeRule<Input>.readAndSend
    /// The user's own membership.
    static let actionClass = ActionClass.membership
    /// The membership reaches `join`.
    static let effect = ToolEffect.command(.reachesState)
    /// A join, or an invitation accepted.
    static let othersSee: Set<VisibleEffect> = [.joinsConversation, .acceptsInvitation]
    /// Joining; answering an invitation.
    static let asksAbout: Set<AskKind> = [.joining, .invitations]
    /// The account may join rooms.
    static let gate = ToolGate<Input>.account(.action(.joinRoom))

    /// `alreadyDone` for a conversation the store shows joined; otherwise the join, after the `joining` step when the
    /// grant asks for it.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        let account = try context.reads.account()
        let room: RoomId
        var via = input.via
        switch input.conversation {
        case .room(let id):
            room = id
        case .alias(let alias):
            // Only the store is read before the person's Allow: an address no held room publishes reaches the server
            // in the join itself, after the Allow, never in a look-up before it.
            guard let held = try await account.read(HeldRoomAddresses.self).room(publishing: alias) else {
                let join = try context.drafts.prepare(JoinAddressCommand(address: alias, via: input.via), in: nil)
                guard account.grant.asks.asks(.joining) else {
                    return .submit(join)
                }
                return .afterFabricStep(try JoiningStep.step(address: alias), join)
            }
            room = held
            if via.isEmpty {
                via = [alias.server]
            }
        }
        if let joined = try await joinedRoom(room, account: account) {
            return .alreadyDone(Outcome(conversation: joined.id, membership: .joined, hiddenByGrant: nil))
        }
        let invited = try await JoiningStep.isInvited(to: room, account: account)
        let join = try context.drafts.prepare(MembershipCommand(room: room, action: .join(via: via), answersInvitation: invited), in: nil)
        guard invited ? account.grant.asks.asks(.newPeople, .invitations, .joining) : account.grant.asks.asks(.joining) else {
            return .submit(join)
        }
        return .afterFabricStep(try JoiningStep.step(room: room, invitedBy: try await JoiningStep.inviter(of: room, account: account)), join)
    }

    /// The membership kind's success names the room; the grant's resolver decides whether the answer may name it.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        switch operation.success.kind {
        case JoinAddressCommand.kind:
            return try await MembershipAnswer.joined(try operation.result(as: JoinAddressCommand.self).room, reads: context.reads)
        default:
            return try await MembershipAnswer.joined(try operation.result(as: MembershipCommand.self).room, reads: context.reads)
        }
    }

    /// The room through the grant's resolver when the account has joined it; `nil` when it has not or the grant hides
    /// it, so the join goes ahead and the server settles it.
    private static func joinedRoom(_ room: RoomId, account: AccountReads) async throws(ToolError) -> VisibleRoom? {
        do {
            return try await account.visibleRoom(.room(room), in: [.joined])
        } catch {
            guard case .conversationNotFound = error else {
                throw error
            }
            return nil
        }
    }
}

/// The membership a join leads to (agent access 15.10).
enum JoinedMembership: String, SchemaEnum, Hashable {
    /// `join`.
    case joined
}

/// The answer of a membership change that joined a room (agent access 4.10, 15.10, 15.11): its ID when the grant's
/// resolver shows it, otherwise no ID and `hidden_by_grant`. The resolver is asked whatever the account's membership is
/// now (every one: a room the user left, was removed or banned from, or knocked on after the operation is still named),
/// and only the grant's filter withholds one: a room the store no longer holds at all is named under a grant that shows
/// every conversation, since nothing there is hidden, and withheld under one that leaves encrypted conversations out,
/// which can no longer tell.
enum MembershipAnswer {
    /// The answer for `room`, which the account joined.
    static func joined(_ room: RoomId, reads: AccountReads) async throws(ToolError) -> JoinConversation.Outcome {
        do {
            let visible = try await reads.visibleRoom(.room(room), in: Set(OwnMembership.allCases))
            return JoinConversation.Outcome(conversation: visible.id, membership: .joined, hiddenByGrant: nil)
        } catch {
            guard case .conversationNotFound = error else {
                throw error
            }
            guard case .unencryptedOnly = reads.grant.rooms else {
                return JoinConversation.Outcome(conversation: room, membership: .joined, hiddenByGrant: nil)
            }
            return JoinConversation.Outcome(conversation: nil, membership: .joined, hiddenByGrant: true)
        }
    }

    /// Whether `room` is hidden by the grant now that the account has joined it.
    static func hidden(_ room: RoomId, reads: AccountReads) async throws(ToolError) -> Bool {
        try await joined(room, reads: reads).hiddenByGrant == true
    }
}
