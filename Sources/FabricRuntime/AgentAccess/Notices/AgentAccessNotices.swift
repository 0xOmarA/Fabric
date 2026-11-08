package import FabricAccount
package import FabricCore
package import FabricStore

/// Agent access's four notices (agent access 2.7, 4.4, 4.7; PN 1.7.10; CR-W12-52, CR-W14-29): an app asking to be
/// approved, a Fabric-side step only the user can answer, an agent's operation waiting for the user, and an agent's
/// send. Declared here so `FabricAgentAccess` posts them without knowing the platform; `FabricPlatform` implements it
/// over the notification presenter (backbone G2).
///
/// They follow the agent access preference, not background delivery or "Notifications on this Mac": the agent posts
/// them in every `serving` and `running` standing whenever agent access is on, under macOS's notification permission,
/// Focus and the account's notification privacy level, and never while agent access is off (the server does not run
/// then). None has an action.
///
/// ```swift
/// await notices.post(.request(AccessRequestNotice(client: key, requester: .named("Claude Code"), code: code, token: token)))
/// ```
package protocol AgentAccessNotices: Sendable {
    /// Posts `notice`, replacing the earlier notice of the same subject; a refusal of the platform (no permission) is
    /// logged and the caller carries on, since every notice also has its place in Settings > Agents.
    func post(_ notice: AgentAccessNotice) async
}

/// One agent-access notice (agent access 2.7).
package enum AgentAccessNotice: Sendable, Hashable {
    /// `fab1.a.request` (4.4 step 3).
    case request(AccessRequestNotice)
    /// `fab1.a.step` (4.7).
    case step(AccessStepNotice)
    /// `fab1.a.attention` (4.7).
    case attention(AccessAttentionNotice)
    /// `fab1.a.sent` (4.2, "Notify me when it sends").
    case sent(AccessSentNotice)
}

/// An app asks to be approved (agent access 4.4 step 3): "“Claude Code” wants to use Fabric", "Review the request in
/// Fabric. Code K7Q-42F."
package struct AccessRequestNotice: Sendable, Hashable {
    /// The client, whose one request notice this replaces.
    package let client: ClientKey
    /// Who asks, as measured.
    package let requester: NoticeRequester
    /// The request code the client's error also names.
    package let code: RequestCode
    /// The notice's 16 random activation bytes; the request row keeps only their SHA-256 (4.4 step 4).
    package let token: ActivationToken

    /// A notice from its parts.
    package init(client: ClientKey, requester: NoticeRequester, code: RequestCode, token: ActivationToken) {
        self.client = client
        self.requester = requester
        self.code = code
        self.token = token
    }

    /// The notice of the request `fields` records, with the activation `token` whose hash the row keeps.
    package init(fields: AccessRequestFields, token: ActivationToken) {
        self.init(client: fields.identity.key, requester: NoticeRequester(fields.identity), code: fields.code, token: token)
    }
}

/// Who a request notice names (agent access 4.4 step 3, 4.5): a signed or platform client by its measured display name,
/// never `clientInfo`; an unsigned one, whose name and icon anyone can choose, by Fabric's own wording and its path.
package enum NoticeRequester: Sendable, Hashable {
    /// `.signed` or `.platform` code with its measured display name, already escaped and capped (`SheetText.name`).
    case named(String)
    /// `.unstable` code with its executable's path, already escaped and capped (`SheetText.path`).
    case unsigned(path: String)

    /// The requester of a measured identity.
    package init(_ identity: ClientIdentity) {
        switch identity.code {
        case .signed, .platform: self = .named(SheetText.name(identity.displayName))
        case .unstable(_, let path): self = .unsigned(path: SheetText.path(path.rawValue))
        }
    }
}

/// A Fabric-side step only the user can answer (agent access 4.7).
package struct AccessStepNotice: Sendable, Hashable {
    /// The step.
    package let step: StepID
    /// The account it acts on, whose privacy level words the notice.
    package let account: AccountKey
    /// The client's display name, already escaped and capped.
    package let client: String
    /// The step's activation token (4.4, CR-W12-107).
    package let token: ActivationToken

    /// A notice from its parts.
    package init(step: StepID, account: AccountKey, client: String, token: ActivationToken) {
        self.step = step
        self.account = account
        self.client = client
        self.token = token
    }
}

/// An agent's operation waits for the user (agent access 4.7): "Claude Code's request needs you in Fabric", once per
/// operation and reason.
package struct AccessAttentionNotice: Sendable, Hashable {
    /// The account the operation acts on.
    package let account: AccountKey
    /// The operation's command.
    package let command: CommandID
    /// The needs-user reason's code, which makes the notice once per operation and reason.
    package let reason: String
    /// The client's display name, already escaped and capped.
    package let client: String

    /// A notice from its parts.
    package init(account: AccountKey, command: CommandID, reason: String, client: String) {
        self.account = account
        self.command = command
        self.reason = reason
        self.client = client
    }
}

/// An agent sent a message (agent access 4.2, "Notify me when it sends"): "Claude Code sent a message in Design",
/// coalesced by the caller to one per client and conversation per 10 minutes.
package struct AccessSentNotice: Sendable, Hashable {
    /// The account it sent from.
    package let account: AccountKey
    /// The client.
    package let client: ClientKey
    /// The client's display name, already escaped and capped.
    package let clientName: String
    /// The conversation, by its store nid (no Matrix identifier reaches the notification database).
    package let room: RoomNid
    /// The conversation's name as the interface shows it.
    package let roomName: UserText

    /// A notice from its parts.
    package init(account: AccountKey, client: ClientKey, clientName: String, room: RoomNid, roomName: UserText) {
        self.account = account
        self.client = client
        self.clientName = clientName
        self.room = room
        self.roomName = roomName
    }
}
