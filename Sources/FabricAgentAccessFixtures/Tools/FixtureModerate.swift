internal import FabricAgentAccess
package import FabricCore
package import FabricMCP
internal import FabricRuntime
internal import FabricStore
package import FabricSync
internal import FabricWork

/// `fixture_moderate {conversation, person, action}` (agent access 7, 7.4, 4.2 rule 4): a command tool of class
/// `moderation` that plans `MembershipCommand` `.invite`, `.kick`, `.ban` or `.unban` of the person behind a Fabric-side
/// step whose sheet draws the value's own Fabric line (the kind's preview), gated by a choice over `action` on the power
/// the value needs (`unban` needs the ban power) with the account joined. When the requested state already holds (the
/// person already invited, gone, banned or not banned) it answers `alreadyDone` with no step and no request, so a
/// second identical call adds nothing (AA-G4), and the outcome names the membership that holds, not the one the value
/// leads to (an unban of a joined person is `join`). Whether it holds comes from the person's member record, or from
/// the record's absence only when the store's member list is complete: the skeleton and snapshot syncs lazy-load
/// members, so under partial coverage a missing record says nothing, and the step and the command go ahead for the
/// server's answer to settle (`FixtureModeration.standing(of:in:)`). Its outcome after a change is `sync.membership`'s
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
        /// The person's `m.room.member` value now: the one the allowed change led to, or for `alreadyDone` the one that
        /// already held (an unban or invite of a joined person is `join`).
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
    /// It invites, removes, bans or unbans another member.
    static let othersSee: Set<VisibleEffect> = [.changesMembership, .invitesPerson]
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

    /// `alreadyDone` with the membership that holds when the member list shows the state holding; otherwise the step,
    /// then the value.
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
        switch input.action.standing(of: input.person, in: members) {
        case .holds(let membership):
            return .alreadyDone(Outcome(conversation: room.id, person: input.person, membership: membership))
        case .needsChange:
            let command = MembershipCommand(room: room.id, action: input.action.value(of: input.person))
            return .afterFabricStep(try Self.step(person: input.person, room: room.id), try context.drafts.prepare(command, in: room))
        }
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
package enum FixtureModeration: String, SchemaEnum, Hashable {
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

    /// Whether the value's state already holds for `person` as `members` shows it (agent access 7.4), and if so the
    /// membership that holds: the person's member record decides when the list has one; a missing record means `leave`
    /// only when the list is complete, and under partial coverage (lazy-loaded members) it decides nothing, so the
    /// change goes ahead and the server's answer settles it. A record whose membership the spec does not define decides
    /// nothing either.
    package func standing(of person: UserId, in members: MemberSet) -> ModerationStanding {
        let current: FixtureMembershipValue
        if let record = members.members.first(where: { $0.user == person }) {
            guard let known = FixtureMembershipValue(record.membership) else {
                return .needsChange
            }
            current = known
        } else {
            guard case .complete = members.completeness else {
                return .needsChange
            }
            current = .leave
        }
        return holds(current) ? .holds(current) : .needsChange
    }

    /// Whether `membership` already is what the value asks for: invited (or joined, which an invitation cannot reach)
    /// for an invite; gone (left or banned) for a kick; banned for a ban; anything but banned for an unban.
    private func holds(_ membership: FixtureMembershipValue) -> Bool {
        switch self {
        case .invite: membership == .invite || membership == .join
        case .kick: membership == .leave || membership == .ban
        case .ban: membership == .ban
        case .unban: membership != .ban
        }
    }
}

/// What the member list says about a moderation value (agent access 7.4): the state holds already, with the membership
/// that holds, or the change goes ahead.
package enum ModerationStanding: Sendable, Hashable {
    /// The state holds; the person's membership now, which the `alreadyDone` outcome reports.
    case holds(FixtureMembershipValue)
    /// It does not hold, or the list cannot say: the step, then the command, whose answer at the server settles it.
    case needsChange
}

/// The spec's `m.room.member` values a fixture's outcome names (agent access 6.3's membership success).
package enum FixtureMembershipValue: String, SchemaEnum, Hashable {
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

    /// The value of a stored member record's membership; `nil` for one the spec does not define.
    init?(_ membership: Membership) {
        switch membership {
        case .join: self = .join
        case .leave: self = .leave
        case .knock: self = .knock
        case .invite: self = .invite
        case .ban: self = .ban
        case .unknown: return nil
        }
    }
}
