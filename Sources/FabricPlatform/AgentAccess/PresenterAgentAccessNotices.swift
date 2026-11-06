package import FabricCore
internal import FabricAccount
internal import FabricStore
package import FabricNotify
package import FabricRuntime
internal import os

/// Agent access's notices over the notification presenter (agent access 2.7, 4.4, 4.7; PN 1.7.10; CR-W14-29): the
/// platform half of `AgentAccessNotices`, which the agent's composition and the test host build over their presenters.
///
/// Each notice is added under its own identifier below `fab1.a.`, which no account's prefix `fab1.<AccountKey>.` and
/// no health identifier can match, so no reconciler, logout wipe or health planner ever lists or removes one; a later
/// notice of the same subject replaces it in place. The privacy level of the notice's account words the step,
/// attention and send notices exactly as it words a message (`hidden`: "Fabric", "New activity"); the request notice
/// names no account and carries no message content, so it is always worded in full. None has an action.
///
/// | Notice | Identifier | Title | Body | Click |
/// |--------|-----------|-------|------|-------|
/// | `fab1.a.request` | `fab1.a.request.<client key>` | "“Claude Code” wants to use Fabric", or "An unsigned program wants to use Fabric" with its path as the subtitle | "Review the request in Fabric. Code K7Q-42F." | `agentRequest` with the token |
/// | `fab1.a.step` | `fab1.a.step.<step id>` | "“Claude Code” needs your answer" | "Review the request in Fabric before anything happens." | `agentStep` with the token |
/// | `fab1.a.attention` | `fab1.a.attention.<command>.<reason>` | "Fabric" | "Claude Code's request needs you in Fabric" | `agentOperation` |
/// | `fab1.a.sent` | `fab1.a.sent.<client key>.<account>.<room nid>` | "Fabric" | "Claude Code sent a message in Design" | the conversation |
///
/// ```swift
/// let notices = PresenterAgentAccessNotices(presenter: presenter, renderer: renderer) { account in await privacy(of: account) }
/// await notices.post(.request(notice))
/// ```
package struct PresenterAgentAccessNotices: AgentAccessNotices {
    /// The identifier prefix of every agent-access notice.
    package static let prefix = "fab1.a."

    /// The notification center.
    private let presenter: any NotificationPresenter
    /// The renderer of the notices' texts.
    private let renderer: NotificationTextRenderer
    /// Each account's notification privacy level, read when a notice of the account is posted.
    private let privacy: @Sendable (AccountKey) async -> NotificationPrivacy

    /// Notices through `presenter`, worded by `renderer`, each account's under the level `privacy` reads.
    package init(
        presenter: any NotificationPresenter, renderer: NotificationTextRenderer, privacy: @escaping @Sendable (AccountKey) async -> NotificationPrivacy
    ) {
        self.presenter = presenter
        self.renderer = renderer
        self.privacy = privacy
    }

    /// Adds `notice`; a presenter that refuses it (no permission) is logged.
    package func post(_ notice: AgentAccessNotice) async {
        let level: NotificationPrivacy
        switch notice {
        case .request: level = .full
        case .step(let step): level = await privacy(step.account)
        case .attention(let attention): level = await privacy(attention.account)
        case .sent(let sent): level = await privacy(sent.account)
        }
        guard let request = Self.request(for: notice, privacy: level, renderer: renderer) else {
            Log.agentAccess.fault("an agent-access notice had no valid identifier")
            return
        }
        do {
            try await presenter.add(request)
        } catch {
            Log.agentAccess.notice("an agent-access notice was not shown: \(String(describing: error), privacy: .public)")
        }
    }

    /// The presenter request of `notice` worded under `privacy`; absent only when its identifier could not be formed.
    package static func request(for notice: AgentAccessNotice, privacy: NotificationPrivacy, renderer: NotificationTextRenderer) -> PresenterRequest? {
        let identifier: String
        let category: NotificationCategory
        let content: RenderedNotificationText
        let activation: ActivationURL
        switch notice {
        case .request(let request):
            guard let code = ActivationRequestCode(request.code.text), let token = ActivationBytes(bytes: request.token.bytes) else {
                return nil
            }
            identifier = "request.\(request.client.hex)"
            category = .agentRequest
            switch request.requester {
            case .named(let name): content = renderer.render(.request(client: name, code: request.code.text))
            case .unsigned(let path): content = renderer.render(.unsignedRequest(path: path, code: request.code.text))
            }
            activation = ActivationURL(.agentAccess(.request(code: code, token: token)))
        case .step(let step):
            guard let id = ActivationBytes(bytes: step.step.bytes), let token = ActivationBytes(bytes: step.token.bytes) else {
                return nil
            }
            identifier = "step.\(step.step.hex)"
            category = .agentStep
            content = renderer.render(privacy == .hidden ? .hidden : .step(client: step.client))
            activation = ActivationURL(.agentAccess(.step(step: id, token: token)))
        case .attention(let attention):
            identifier = "attention.\(attention.command.description).\(Self.field(attention.reason))"
            category = .agentAttention
            content = renderer.render(privacy == .hidden ? .hidden : .attention(client: attention.client))
            activation = ActivationURL(.agentAccess(.operation(account: attention.account, command: attention.command)))
        case .sent(let sent):
            identifier = "sent.\(sent.client.hex).\(sent.account.rawValue).\(sent.room.value)"
            category = .agentSent
            content = renderer.render(privacy == .hidden ? .hidden : .sent(client: sent.clientName, room: sent.roomName))
            activation = ActivationURL(.notification(NotificationDestination(account: sent.account, target: .room(sent.room))))
        }
        guard let id = try? NotificationIdentifier(prefix + identifier) else {
            return nil
        }
        return PresenterRequest(
            identifier: id, threadIdentifier: prefix + "group", category: category, content: content, sound: .standard, interruption: .active,
            activation: activation, relevance: .other, marker: .plain)
    }

    /// A reason code as an identifier field: letters, digits, `-` and `_` kept, anything else as `_`, so a code can
    /// never add a field.
    private static func field(_ text: String) -> String {
        String(
            text.unicodeScalars.map { scalar -> Character in
                let kept = ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "-" || scalar == "_"
                return kept ? Character(scalar) : "_"
            })
    }
}
