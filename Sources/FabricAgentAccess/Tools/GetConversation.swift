internal import FabricCore
internal import FabricJSON
internal import FabricMCP
internal import FabricProtocol
internal import FabricStore
internal import FabricSync

/// `get_conversation` (agent access 15.3): one conversation's details, resolved by the grant's resolver from a room ID
/// or an alias (the store first, then the account's server) among the rooms the user is in, is invited to or left, so a
/// room the grant hides, or one the account was never in, is `conversation_not_found` (no peeking in this version). It
/// reads the room's summary, counts and current state through the room-scoped repositories and answers which tools may
/// be used in it now (`available_actions`), from the same room and account gates the dispatcher checks, with the fact
/// that refuses each other one. Members are listed admins first, then moderators, then the others, each group by who
/// spoke last. An invitation shows only what its stripped state gives, and no members; a left room shows its last known
/// state as `membership: left`.
enum GetConversation: QueryTool {
    /// The conversation.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The conversation.
        let conversation: ConversationRef

        /// The shape.
        static let shape = ObjectShape(Input.init(account:conversation:), .account(\.account), .conversation(\.conversation))
    }

    /// The details.
    struct Output: ToolOutput {
        /// The room.
        let id: RoomId
        /// Its name as the sidebar shows it.
        let name: UntrustedText
        /// Its topic.
        let topic: UntrustedText?
        /// Its canonical alias, as its state names it.
        let canonicalAlias: UntrustedText?
        /// A direct chat, a group or a space.
        let kind: ConversationKindValue
        /// Joined, invited or left.
        let membership: ConversationMembershipValue
        /// Whether it is encrypted.
        let encrypted: Bool
        /// Its room version.
        let roomVersion: FabricSentence?
        /// Its join rule.
        let joinRule: JoinRuleValue?
        /// Who may read its history.
        let historyVisibility: HistoryVisibilityValue?
        /// Its joined members.
        let memberCount: Int64
        /// Up to 20 members, admins first.
        let members: [ConversationMember]
        /// Whether the members listed are only some of them.
        let membersPartial: Bool
        /// The account's own role.
        let yourRole: MemberRole
        /// Its unread counts.
        let unread: UnreadCounts
        /// The invitation, for an invited room.
        let invite: InviteFacts?
        /// The room that replaced it, after an upgrade.
        let replacedBy: RoomId?
        /// The tools that may be used in it now.
        let availableActions: [ToolName]
        /// The others, with why.
        let unavailableActions: [UnavailableTool]

        /// The shape.
        static let shape = ObjectShape(
            Output.init(
                id:name:topic:canonicalAlias:kind:membership:encrypted:roomVersion:joinRule:historyVisibility:memberCount:members:membersPartial:yourRole:
                unread:invite:replacedBy:availableActions:unavailableActions:),
            Field("id", \.id, doc: "The room ID."), Field("name", \.name, doc: "The conversation's name as Fabric's sidebar shows it."),
            Field("topic", \.topic, doc: "The conversation's topic."),
            Field("canonical_alias", \.canonicalAlias, doc: "The conversation's address, as its state names it."),
            Field("kind", \.kind, doc: "direct, group or space."),
            Field("membership", \.membership, doc: "joined, invited for an invitation, or left for a conversation you left (its last known state)."),
            Field("encrypted", \.encrypted, doc: "Whether messages are end-to-end encrypted."),
            Field("room_version", \.roomVersion, doc: "The room version."), Field("join_rule", \.joinRule, doc: "Who may join: public, invite, knock, restricted."),
            Field("history_visibility", \.historyVisibility, doc: "Who may read the history: shared, invited, joined or world_readable."),
            Field("member_count", \.memberCount, doc: "How many members joined."),
            Field("members", \.members, doc: "Up to 20 members, admins first, then moderators, then others, each group by who spoke last."),
            Field("members_partial", \.membersPartial, doc: "Whether the members listed are only some of the members."),
            Field("your_role", \.yourRole, doc: "Your role: admin, moderator or member."), Field("unread", \.unread, doc: "Unread counts."),
            Field("invite", \.invite, doc: "The invitation, when you are invited."),
            Field("replaced_by", \.replacedBy, doc: "The conversation that replaced this one after an upgrade."),
            Field("available_actions", \.availableActions, doc: "The tools you can use in this conversation now."),
            Field("unavailable_actions", \.unavailableActions, doc: "The other tools, each with the fact that keeps it off."))
    }

    /// The wire name.
    static let name: ToolName = "get_conversation"
    /// The title.
    static let title: StaticString = "Get Conversation"
    /// What the model reads.
    static let description: ToolDescription =
        "Get one conversation's details: name, topic, members, encryption, your role, and which tools you can use in it now (available_actions), with the reason for the others. Accepts a room ID or an alias."
    /// Read Only.
    static let scope = ScopeRule<Input>.read
    /// Reads a conversation.
    static let effect = ToolEffect.reads

    /// The most members a result lists.
    static let memberLimit = 20
    /// How many of the newest timeline rows the member order reads for who spoke last.
    static let recentRows = 200

    /// The room's details through the grant's resolver and the room-scoped repositories.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        let account = try context.account()
        let room = try await account.visibleRoom(input.conversation, in: [.joined, .invited, .left])
        let facts = try await account.room(RoomFactsRepository.self, in: room)
        let summaries = try await account.room(RoomSummaryRepository.self, in: room)
        let messages = try await account.room(ConversationMessages.self, in: room)
        let capabilities = await account.standing()?.capabilities
        let summarised: RoomSummaryLookup
        do throws(StoreFailure) {
            summarised = try await summaries.summary()
        } catch {
            throw ToolError(store: error)
        }
        guard case .summarised(let summary) = summarised else {
            throw .conversationNotFound
        }
        do throws(StoreFailure) {
            let own = try await facts.ownMembership()
            let invited: Bool
            var left = false
            var invite: InviteFacts?
            switch own {
            case .known(.invited(let inviter)):
                invited = true
                let at = summary.activity.timestamp > 0 ? summary.activity.timestamp : nil
                if case .named(let person) = inviter {
                    invite = InviteFacts(invitedBy: person, at: at)
                } else {
                    invite = InviteFacts(invitedBy: nil, at: at)
                }
            case .known(.left):
                invited = false
                left = true
            case .known, .confirmedAbsent, .unknown, .unavailable:
                invited = false
            }
            let roomCapabilities = try await facts.capabilities()
            let powers: RoomPowerFacts? =
                if case .known(let known) = roomCapabilities.powerReading { known } else { nil }
            let memberSet = try await facts.members()
            let joined = memberSet.members.filter { $0.membership == .join }
            var listed: [ConversationMember] = []
            var partial: Bool = if case .complete = memberSet.completeness { false } else { true }
            if !invited {
                let spoke = try await messages.recentSenders(rows: recentRows)
                let recency = Dictionary(spoke.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
                let ranked = Self.ordered(joined.map { member in (member.user, MemberRole(powers?.power(of: member.user))) }, recency: recency)
                for (user, role) in ranked.prefix(memberLimit) {
                    let name: UntrustedText?
                    switch try await summaries.memberName(of: user) {
                    case .named(let text): name = UntrustedText.nonEmpty(text)
                    case .notNamed: name = nil
                    }
                    listed.append(ConversationMember(person: user, name: name, role: role))
                }
                partial = partial || ranked.count > memberLimit
            }
            let encryption = try await facts.encryption()
            let encrypted: Bool = if case .encrypted = encryption { true } else { summary.encryption == .encrypted || summary.encryption == .encryptedDowngradeWarning }
            let version: FabricSentence? =
                if case .known(let known) = try await facts.roomVersion() { FabricSentence(known.rawValue) } else { nil }
            let history: HistoryVisibilityValue? =
                if case .known(let known) = try await facts.historyVisibility() { HistoryVisibilityValue(known) } else { nil }
            let rule = try await word(of: "m.room.join_rules", member: "join_rule", facts).map { JoinRuleValue(JoinRule(wireValue: $0)) }
            let offers = context.offers.inConversation(on: account.grant, capabilities: capabilities, room: roomCapabilities)
            var memberCount = Int64(joined.count)
            if !invited {
                memberCount = try await facts.joinedMemberCount()
            }
            let unread: UnreadCounts =
                switch try await facts.unread() {
                case .counted(let counts): UnreadCounts(messages: Int64(counts.total.unread.value), mentions: Int64(counts.total.highlight.value))
                case .notCounted: UnreadCounts(messages: 0, mentions: 0)
                }
            let membership: ConversationMembershipValue = invited ? .invited : left ? .left : .joined
            return Output(
                id: room.id, name: UntrustedText(roomName: summary.displayName), topic: try await text(of: "m.room.topic", member: "topic", facts),
                canonicalAlias: try await text(of: "m.room.canonical_alias", member: "alias", facts),
                kind: summary.kind == .space ? .space : summary.directness == .direct ? .direct : .group, membership: membership,
                encrypted: encrypted, roomVersion: version, joinRule: rule,
                historyVisibility: history, memberCount: memberCount, members: listed, membersPartial: invited || partial,
                yourRole: MemberRole(powers?.power(of: account.user)), unread: unread, invite: invite, replacedBy: summary.successor,
                availableActions: offers.available,
                unavailableActions: offers.unavailable.map { UnavailableTool(tool: $0.tool, fact: FabricSentence($0.fact.text)) })
        } catch {
            throw ToolError(store: error)
        }
    }

    /// `members` in the order a result lists them: admins first, then moderators, then the others; within a role who spoke
    /// last first (`recency`, 0 the newest), then those who did not speak recently by user ID.
    static func ordered(_ members: [(UserId, MemberRole)], recency: [UserId: Int]) -> [(UserId, MemberRole)] {
        members.sorted { lhs, rhs in
            if lhs.1.rank != rhs.1.rank {
                return lhs.1.rank < rhs.1.rank
            }
            let left = recency[lhs.0] ?? Int.max
            let right = recency[rhs.0] ?? Int.max
            return left != right ? left < right : lhs.0.rawValue < rhs.0.rawValue
        }
    }

    /// The string member `member` of the room's current `type` state content as user text, when the store holds it.
    private static func text(of type: String, member: String, _ facts: RoomFactsRepository) async throws(StoreFailure) -> UntrustedText? {
        try await word(of: type, member: member, facts).flatMap { UntrustedText.nonEmpty(UserText($0)) }
    }

    /// The string member `member` of the room's current `type` state content, when the store holds it.
    private static func word(of type: String, member: String, _ facts: RoomFactsRepository) async throws(StoreFailure) -> String? {
        guard let eventType = try? EventType(type), case .known(let content) = try await facts.stateContent(of: eventType, at: StateKey("")),
            case .object(let object) = content, case .string(let text)? = object[JSONKey(member)]
        else {
            return nil
        }
        return text
    }
}

/// One member of a conversation.
struct ConversationMember: ToolOutput, Hashable {
    /// The member.
    let person: UserId
    /// Their name in the conversation.
    let name: UntrustedText?
    /// Their role.
    let role: MemberRole

    /// The shape.
    static let shape = ObjectShape(
        ConversationMember.init(person:name:role:), Field("person", \.person, doc: "The member's Matrix ID."),
        Field("name", \.name, doc: "Their name in this conversation, for reading only."), Field("role", \.role, doc: "admin, moderator or member."))
}

/// A member's role by power level: admin at 100 or as a creator, moderator at 50.
enum MemberRole: String, SchemaEnumValue {
    /// Power 100 or more, or a creator.
    case admin
    /// Power 50 or more.
    case moderator
    /// Anyone else.
    case member

    /// The role of `power`; unknown power is a member's.
    init(_ power: EffectivePower?) {
        switch power {
        case .creator: self = .admin
        case .level(let level) where level >= 100: self = .admin
        case .level(let level) where level >= 50: self = .moderator
        case .level, .none: self = .member
        }
    }

    /// Admins sort first.
    var rank: Int {
        switch self {
        case .admin: 0
        case .moderator: 1
        case .member: 2
        }
    }
}

/// An invitation's facts.
struct InviteFacts: ToolOutput, Hashable {
    /// Who sent it, when the stripped state names them.
    let invitedBy: UserId?
    /// When it arrived, in milliseconds since 1970 on its server's clock, when known.
    let at: Int64?

    /// The shape.
    static let shape = ObjectShape(
        InviteFacts.init(invitedBy:at:), Field("invited_by", \.invitedBy, doc: "Who invited you."),
        Field("at", \.at, doc: "When the invitation arrived, in milliseconds since 1970."))
}

/// The account's membership of a conversation `get_conversation` describes.
enum ConversationMembershipValue: String, SchemaEnumValue {
    /// Joined.
    case joined
    /// Invited.
    case invited
    /// Left, or removed: the conversation's last known state.
    case left
}

/// A room's join rule (`m.room.join_rules`).
enum JoinRuleValue: String, SchemaEnumValue {
    /// Anyone may join.
    case `public`
    /// By invitation.
    case invite
    /// One asks to join.
    case knock
    /// Members of other rooms may join.
    case restricted
    /// Members of other rooms may join, anyone may ask.
    case knockRestricted = "knock_restricted"
    /// Private.
    case `private`
    /// A rule this version does not know.
    case other

    /// The value of `rule`.
    init(_ rule: JoinRule) {
        switch rule {
        case .public: self = .public
        case .invite: self = .invite
        case .knock: self = .knock
        case .restricted: self = .restricted
        case .knockRestricted: self = .knockRestricted
        case .private: self = .private
        case .unknown: self = .other
        }
    }
}

/// Who may read a room's history (`m.room.history_visibility`).
enum HistoryVisibilityValue: String, SchemaEnumValue {
    /// Members, from the moment they were invited.
    case invited
    /// Members, from the moment they joined.
    case joined
    /// Members, all of it.
    case shared
    /// Anyone.
    case worldReadable = "world_readable"
    /// A setting this version does not know.
    case other

    /// The value of `visibility`.
    init(_ visibility: HistoryVisibility) {
        switch visibility {
        case .invited: self = .invited
        case .joined: self = .joined
        case .shared: self = .shared
        case .worldReadable: self = .worldReadable
        case .unknown: self = .other
        }
    }
}
