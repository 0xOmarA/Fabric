internal import FabricCore
internal import FabricE2EE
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
        let conversation: ConversationRef

        static let shape = ObjectShape(Input.init(account:conversation:), .account(\.account), .conversation(\.conversation))
    }

    /// The details.
    struct Output: ToolOutput {
        let id: RoomId
        /// Its name as the sidebar shows it.
        let name: UntrustedText
        let topic: UntrustedText?
        /// Its canonical alias, as its state names it.
        let canonicalAlias: UntrustedText?
        /// A direct chat, a group or a space.
        let kind: ConversationKindValue
        /// Joined, invited or left.
        let membership: ConversationMembershipValue
        let encrypted: Bool
        /// Its room version.
        let roomVersion: FabricSentence?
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
        let unread: UnreadCounts
        /// The invitation, for an invited room.
        let invite: InviteFacts?
        /// The room that replaced it, after an upgrade.
        let replacedBy: RoomId?
        /// The tools that may be used in it now.
        let availableActions: [ToolName]
        /// The others, with why.
        let unavailableActions: [UnavailableTool]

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
    static let title: StaticString = "Get Conversation"
    /// What the model reads.
    static let description: ToolDescription =
        "Get one conversation's details: name, topic, members, encryption, your role, and which tools you can use in it now (available_actions), with the reason for the others. Accepts a room ID or an alias."
    static let effect = ToolEffect.reads

    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        let account = try context.account()
        let room = try await account.visibleRoom(input.conversation, in: [.joined, .invited, .left])
        let reader = try await account.conversation(room)
        let capabilities = await account.standing()?.capabilities
        let details: ConversationDetails?
        do {
            details = try await reader.details()
        } catch {
            throw ToolError(store: error)
        }
        guard let details else { throw .conversationNotFound }
        let summary = details.summary
        let membership: ConversationMembershipValue
        var invite: InviteFacts?
        switch details.membership {
        case .invited(let by):
            membership = .invited
            let user: UserId? = if case .named(let user) = by { user } else { nil }
            invite = InviteFacts(invitedBy: user, at: summary.activity.timestamp > 0 ? summary.activity.timestamp : nil)
        case .left: membership = .left
        case .joined: membership = .joined
        case .knocked, .banned, .outsider: throw .conversationNotFound
        }
        let offers = context.offers.inConversation(on: account.grant, capabilities: capabilities, room: details.permissions)
        let version: FabricSentence? = if case .known(let v) = details.version { FabricSentence(v.rawValue) } else { nil }
        let history: HistoryVisibilityValue? = if case .known(let h) = details.history { HistoryVisibilityValue(h) } else { nil }
        let unread: UnreadCounts = switch details.unread {
        case .counted(let counts): UnreadCounts(messages: Int64(counts.total.unread.value), mentions: Int64(counts.total.highlight.value))
        case .notCounted: UnreadCounts(messages: 0, mentions: 0)
        }
        let members = details.members.map { member in
            ConversationMember(person: member.user, name: member.name.flatMap(UntrustedText.nonEmpty), role: MemberRole(member.role))
        }
        return Output(
            id: room.id, name: UntrustedText(roomName: summary.displayName),
            topic: details.topic.flatMap { UntrustedText.nonEmpty(UserText($0)) },
            canonicalAlias: details.alias.flatMap { UntrustedText.nonEmpty(UserText($0)) },
            kind: summary.kind == .space ? .space : summary.directness == .direct ? .direct : .group, membership: membership,
            encrypted: details.encrypted, roomVersion: version, joinRule: details.joinRule.map { JoinRuleValue(JoinRule(wireValue: $0)) },
            historyVisibility: history, memberCount: details.count, members: members, membersPartial: details.partial,
            yourRole: MemberRole(details.permissions.listedRole(of: account.user)), unread: unread, invite: invite, replacedBy: summary.successor,
            availableActions: offers.available,
            unavailableActions: offers.unavailable.map { UnavailableTool(tool: $0.tool, fact: FabricSentence($0.fact.text)) })
    }
}

/// One member of a conversation.
struct ConversationMember: ToolOutput, Hashable {
    let person: UserId
    let name: UntrustedText?
    let role: MemberRole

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

    init(_ role: RoomRole) {
        switch role {
        case .creator, .admin: self = .admin
        case .moderator: self = .moderator
        case .member: self = .member
        }
    }
}

/// An invitation's facts.
struct InviteFacts: ToolOutput, Hashable {
    /// Who sent it, when the stripped state names them.
    let invitedBy: UserId?
    /// When it arrived, in milliseconds since 1970 on its server's clock, when known.
    let at: Int64?

    static let shape = ObjectShape(
        InviteFacts.init(invitedBy:at:), Field("invited_by", \.invitedBy, doc: "Who invited you."),
        Field("at", \.at, doc: "When the invitation arrived, in milliseconds since 1970."))
}

/// The account's membership of a conversation `get_conversation` describes.
enum ConversationMembershipValue: String, SchemaEnumValue {
    case joined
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
    case `private`
    /// A rule this version does not know.
    case other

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
