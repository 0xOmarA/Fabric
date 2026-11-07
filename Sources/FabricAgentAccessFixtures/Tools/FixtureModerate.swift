internal import FabricAgentAccess
internal import FabricCore
internal import FabricMCP
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// `fixture_moderate {conversation, person, action}` (agent access 7, 7.4, 4.2 rule 4): a command tool of class
/// `moderation` that plans `MembershipCommand` `.invite`, `.kick`, `.ban` or `.unban` of the person behind a Fabric-side
/// step whose sheet draws the value's own Fabric line (the kind's preview), gated by a choice over `action` on the power
/// the value needs (`unban` needs the ban power) with the account joined. When the requested state already holds (the
/// person already invited, gone, banned or not banned, as the store's member list shows) it answers `alreadyDone` with
/// no step and no request, so a second identical call adds nothing (AA-G4). Its outcome is `sync.membership`'s
/// `{room, person, membership}` success, so every moderation value of the kind is driven before a real tool needs it.
enum FixtureModerate: CommandTool {
    /// The conversation, the person and the change.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The conversation.
        let conversation: ConversationRef
        /// The person the change names.
        let person: UserId
        /// The change.
        let action: FixtureModeration

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:conversation:person:action:), .account(\.account), .conversation(\.conversation),
            Field("person", \.person, doc: "The person the change names."), Field("action", \.action, doc: "The change to make."))
    }

    /// The membership that holds.
    struct Outcome: ToolOutput, Hashable {
        /// The conversation.
        let conversation: RoomId
        /// The person.
        let person: UserId
        /// The spec's `m.room.member` value the change leads to.
        let membership: FixtureMembershipValue

        /// The shape.
        static let shape = ObjectShape(
            Outcome.init(conversation:person:membership:), Field("conversation", \.conversation, doc: "The conversation."),
            Field("person", \.person, doc: "The person."), Field("membership", \.membership, doc: "The person's membership now."))
    }

    /// The wire name.
    static let name: ToolName = "fixture_moderate"
    /// The title.
    static let title: StaticString = "Fixture Moderate"
    /// What the model reads.
    static let description: ToolDescription =
        "Test fixture: invites, removes, bans or lifts the ban of a person in a conversation, once the user allows it in Fabric."
    /// Read and Send.
    static let scope = ScopeRule<Input>.readAndSend
    /// Every value targets another person.
    static let actionClass = ActionClass.moderation
    /// The person's membership reaches a state.
    static let effect = ToolEffect.command(.reachesState)
    /// The power each value needs, with the account joined.
    static let gate = ToolGate<Input>.all([
        .room(.membership([.joined]), at: \.conversation),
        .choice(
            ChoiceGate(
                \.action,
                [
                    .invite: .room(.power(.invite), at: \.conversation), .kick: .room(.power(.kick), at: \.conversation),
                    .ban: .room(.power(.ban), at: \.conversation), .unban: .room(.power(.ban), at: \.conversation),
                ])),
    ])

    /// `alreadyDone` when the person's membership is already what the value leads to; otherwise the step, then the
    /// value.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        let account = try context.reads.account()
        let room = try await account.visibleRoom(input.conversation, in: [.joined])
        let facts = try await account.room(RoomFactsRepository.self, in: room)
        let members: MemberSet
        do throws(StoreFailure) {
            members = try await facts.members()
        } catch {
            throw ToolError(store: error)
        }
        let current = members.members.first { $0.user == input.person }?.membership
        if input.action.holds(current) {
            return .alreadyDone(Outcome(conversation: room.id, person: input.person, membership: input.action.leadsTo))
        }
        let command = MembershipCommand(room: room.id, action: input.action.value(of: input.person))
        return .afterFabricStep(try Self.step(person: input.person, room: room.id), try context.drafts.prepare(command, in: room))
    }

    /// The membership the kind's registered success holds.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        let success = try operation.result(as: MembershipCommand.self)
        return Outcome(conversation: success.room, person: success.person, membership: FixtureMembershipValue(success.membership))
    }

    /// The step: who and where, with the prepared command shown, which carries the value's own Fabric line.
    private static func step(person: UserId, room: RoomId) throws(ToolError) -> FabricStep {
        do {
            return try FabricStep(
                kind: try StepKindName("fixture_moderate"), template: try StepTemplate("{client} wants to change who is in a conversation for {account}."),
                slots: [.client, .account], rows: [StepRow(label: .person, value: .user(person)), StepRow(label: .conversation, value: .room(room))],
                preparedCommand: .shown, confirm: .allow, confirmStyle: .destructive)
        } catch {
            throw .internalFault(FaultReference.logged("fixture_moderate's fixed step did not build"))
        }
    }
}

/// The moderation values of `sync.membership` (agent access 7.4), one per `MembershipAction` case that targets another
/// person.
enum FixtureModeration: String, SchemaEnum, Hashable {
    /// Invite the person.
    case invite
    /// Remove the person.
    case kick
    /// Ban the person.
    case ban
    /// Lift the person's ban.
    case unban

    /// The engine's value for `person`.
    func value(of person: UserId) -> MembershipAction {
        switch self {
        case .invite: .invite(person)
        case .kick: .kick(person)
        case .ban: .ban(person)
        case .unban: .unban(person)
        }
    }

    /// The membership the value leads to.
    var leadsTo: FixtureMembershipValue {
        switch self {
        case .invite: .invite
        case .kick, .unban: .leave
        case .ban: .ban
        }
    }

    /// Whether the person's stored membership (`nil`: the store knows no member event of the person) already is what
    /// the value leads to: invited (or joined, which an invitation cannot reach) for an invite; gone for a kick; banned
    /// for a ban; not banned for an unban.
    func holds(_ membership: Membership?) -> Bool {
        switch self {
        case .invite: membership == .invite || membership == .join
        case .kick: membership == nil || membership == .leave || membership == .ban
        case .ban: membership == .ban
        case .unban: membership != .ban
        }
    }
}

/// The spec's `m.room.member` values a fixture's outcome names (agent access 6.3's membership success).
enum FixtureMembershipValue: String, SchemaEnum, Hashable {
    /// `join`.
    case join
    /// `leave`.
    case leave
    /// `knock`.
    case knock
    /// `invite`.
    case invite
    /// `ban`.
    case ban

    /// The value of the kind's `ExpectedMembership`.
    init(_ membership: ExpectedMembership) {
        switch membership {
        case .join: self = .join
        case .leave: self = .leave
        case .knock: self = .knock
        case .invite: self = .invite
        case .ban: self = .ban
        }
    }
}
