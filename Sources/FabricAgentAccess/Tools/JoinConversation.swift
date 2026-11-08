internal import FabricAccount
internal import FabricCore
internal import FabricMCP
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// `join_conversation` (agent access 15.10): joins a conversation by room ID or alias with the membership command the
/// interface's join sends (`MembershipCommand` `.join(via:)`), accepting a pending invitation as a join does. An alias
/// is resolved through the account's homeserver, whose servers become `via` when the call gives none; an unknown alias
/// is `conversation_not_found`. A conversation already joined is `alreadyDone` with no request and no step, so a
/// repeated call changes nothing (an idempotent `reachesState`). With the grant's "Ask before joining conversations" on,
/// the join waits for the user's Allow in the `joining` step (`JoiningStep`), and nothing reaches the server before it.
/// The operation succeeds once the store shows the user joined; a ban ends `failed` with the kind's `not_permitted`,
/// and the refused join leaves the room's lane (`AgentCommandFailures`). A joined room the grant hides (encrypted, with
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
            let resolved = try await account.resolve(alias)
            room = resolved.room
            if via.isEmpty {
                via = Array(resolved.servers.prefix(3))
            }
        }
        if let joined = try await joinedRoom(room, account: account) {
            return .alreadyDone(Outcome(conversation: joined.id, membership: .joined, hiddenByGrant: nil))
        }
        let join = try context.drafts.prepare(MembershipCommand(room: room, action: .join(via: via)), in: nil)
        guard case .ask = account.grant.joining else {
            return .submit(join)
        }
        return .afterFabricStep(try JoiningStep.step(room: room, invitedBy: try await JoiningStep.inviter(of: room, account: account)), join)
    }

    /// The membership kind's success names the room; the grant's resolver decides whether the answer may name it.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        let joined = try operation.result(as: MembershipCommand.self)
        return try await MembershipAnswer.joined(joined.room, reads: context.reads)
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
/// resolver shows it, otherwise no ID and `hidden_by_grant`.
enum MembershipAnswer {
    /// The answer for `room`, which the account has joined.
    static func joined(_ room: RoomId, reads: AccountReads) async throws(ToolError) -> JoinConversation.Outcome {
        do {
            let visible = try await reads.visibleRoom(.room(room), in: [.joined])
            return JoinConversation.Outcome(conversation: visible.id, membership: .joined, hiddenByGrant: nil)
        } catch {
            guard case .conversationNotFound = error else {
                throw error
            }
            return JoinConversation.Outcome(conversation: nil, membership: .joined, hiddenByGrant: true)
        }
    }

    /// Whether `room` is hidden by the grant now that the account has joined it.
    static func hidden(_ room: RoomId, reads: AccountReads) async throws(ToolError) -> Bool {
        try await joined(room, reads: reads).hiddenByGrant == true
    }
}

/// The `joining` step (agent access 4.2, 4.7, 15.10, 15.11): with the grant's "Ask before joining conversations" on, a
/// join of a conversation the user has not joined, the acceptance of an invitation among them, waits for the user's
/// Allow in Fabric's step sheet: "{client} wants to join a conversation for you.", the labelled rows Conversation and,
/// for a pending invitation, Invited by, the prepared command shown (a join that carries a message shows the message),
/// confirm Allow. Nothing reaches the server before Allow, and Don't Allow ends the operation `cancelled`.
enum JoiningStep {
    /// The step for a join of `room`, naming `invitedBy` when a pending invitation names its sender.
    static func step(room: RoomId, invitedBy: UserId?) throws(ToolError) -> FabricStep {
        var rows = [StepRow(label: .conversation, value: .room(room))]
        if let invitedBy {
            rows.append(StepRow(label: .invitedBy, value: .user(invitedBy)))
        }
        do {
            return try FabricStep(
                kind: try StepKindName("joining"), template: try StepTemplate("{client} wants to join a conversation for you."), slots: [.client], rows: rows,
                preparedCommand: .shown, confirm: .allow, confirmStyle: .standard)
        } catch {
            throw .internalFault(FaultReference.logged("the joining step's fixed parts did not build"))
        }
    }

    /// Who invited the account to `room`, when the grant's resolver shows a pending invitation whose stripped state names
    /// its sender; `nil` for a room the account is not invited to, one the grant hides, or an unnamed sender.
    static func inviter(of room: RoomId, account: AccountReads) async throws(ToolError) -> UserId? {
        let visible: VisibleRoom
        do {
            visible = try await account.visibleRoom(.room(room), in: [.invited])
        } catch {
            guard case .conversationNotFound = error else {
                throw error
            }
            return nil
        }
        let facts = try await account.room(RoomFactsRepository.self, in: visible)
        let membership: Knowledge<OwnMembershipFact>
        do throws(StoreFailure) {
            membership = try await facts.ownMembership()
        } catch {
            throw ToolError(store: error)
        }
        guard case .known(.invited(inviter: .named(let inviter))) = membership else {
            return nil
        }
        return inviter
    }
}
