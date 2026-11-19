package import FabricCore
internal import FabricRichText
internal import FabricStringsBase

/// What an agent-access notice says (agent access 2.7, 4.4 step 3, 4.7; CR-W14-29), rendered by
/// `NotificationTextRenderer` with the same tables as every other notice. The client's name and an unsigned program's
/// path are arguments of a template, isolated like any user content, and were already escaped and capped by
/// `SheetText` (agent access 4.5); the privacy level chose `hidden` before rendering, so nothing hidden is here.
package enum AgentAccessText: Sendable, Equatable {
    /// "“Claude Code” wants to use Fabric", "Review the request in Fabric. Code K7Q-42F."
    case request(client: String, code: String)
    /// "An unsigned program wants to use Fabric" with the program's path as the subtitle, and the request's body.
    case unsignedRequest(path: String, code: String)
    /// "“Claude Code” needs your answer", "Review the request in Fabric before anything happens."
    case step(client: String)
    /// "Fabric", "Claude Code's request needs you in Fabric".
    case attention(client: String)
    /// "Fabric", "Claude Code sent a message in Design". The room's name is one line of at most `roomNameLimit`
    /// clusters (`PlainProjection.line(of:limit:)`): it is someone else's text under Fabric's own title (hostile-input
    /// B19).
    case sent(client: String, room: UserText)
    /// The privacy level hides everything: "Fabric", "New activity".
    case hidden

    /// The most grapheme clusters of a room's name in the sent notice.
    package static let roomNameLimit = 64
}

extension NotificationTextRenderer {
    /// The rendered text of an agent-access notice.
    package func render(_ text: AgentAccessText) -> RenderedNotificationText {
        let fabric = L10n.notificationHiddenTitle(resolver: resolver)
        switch text {
        case .request(let client, let code):
            return RenderedNotificationText(
                title: L10n.agentRequestTitle(client: client, resolver: resolver), subtitle: nil, body: L10n.agentRequestBody(code: code, resolver: resolver))
        case .unsignedRequest(let path, let code):
            return RenderedNotificationText(
                title: L10n.agentRequestUnsignedTitle(resolver: resolver), subtitle: path, body: L10n.agentRequestBody(code: code, resolver: resolver))
        case .step(let client):
            return RenderedNotificationText(
                title: L10n.agentStepTitle(client: client, resolver: resolver), subtitle: nil, body: L10n.agentStepBody(resolver: resolver))
        case .attention(let client):
            return RenderedNotificationText(title: fabric, subtitle: nil, body: L10n.agentAttentionBody(client: client, resolver: resolver))
        case .sent(let client, let room):
            let line = PlainProjection.line(of: room, limit: AgentAccessText.roomNameLimit)
            return RenderedNotificationText(title: fabric, subtitle: nil, body: L10n.agentSentBody(client: client, room: line, resolver: resolver))
        case .hidden:
            return RenderedNotificationText(title: fabric, subtitle: nil, body: L10n.notificationNewActivity(resolver: resolver))
        }
    }
}
