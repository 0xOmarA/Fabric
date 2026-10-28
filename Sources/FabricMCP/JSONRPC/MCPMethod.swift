/// Every request method Fabric knows, as a closed set (agent access 1.2 rule 4, 3.6): a method string becomes one of
/// these at the edge, and nothing past it compares strings.
package enum MCPMethod: Sendable, Hashable, CaseIterable {
    /// `server/discover` (2026-07-28).
    case discover
    /// `initialize` (legacy).
    case initialize
    /// `ping` (legacy).
    case ping
    /// `tools/list`.
    case toolsList
    /// `tools/call`.
    case toolsCall
    /// `resources/list`.
    case resourcesList
    /// `resources/templates/list`.
    case resourceTemplatesList
    /// `resources/read`.
    case resourcesRead
    /// `subscriptions/listen` (2026-07-28).
    case subscriptionsListen
    /// `resources/subscribe` (legacy).
    case resourcesSubscribe
    /// `resources/unsubscribe` (legacy).
    case resourcesUnsubscribe
    /// `prompts/list`.
    case promptsList
    /// `prompts/get`.
    case promptsGet
    /// Methods a revision defines that Fabric does not serve: logging, completion, sampling, roots, tasks.
    case unsupported
    /// Anything else.
    case unknown

    /// The method a request names.
    package init(name: String) {
        self =
            switch name {
            case "server/discover": .discover
            case "initialize": .initialize
            case "ping": .ping
            case "tools/list": .toolsList
            case "tools/call": .toolsCall
            case "resources/list": .resourcesList
            case "resources/templates/list": .resourceTemplatesList
            case "resources/read": .resourcesRead
            case "subscriptions/listen": .subscriptionsListen
            case "resources/subscribe": .resourcesSubscribe
            case "resources/unsubscribe": .resourcesUnsubscribe
            case "prompts/list": .promptsList
            case "prompts/get": .promptsGet
            case "logging/setLevel", "completion/complete", "sampling/createMessage", "roots/list":
                .unsupported
            default:
                name.hasPrefix("tasks/") ? .unsupported : .unknown
            }
    }

    /// The method's name for `.public` logs; unknown methods log no bytes of their name.
    package var logName: StaticString {
        switch self {
        case .discover: "server/discover"
        case .initialize: "initialize"
        case .ping: "ping"
        case .toolsList: "tools/list"
        case .toolsCall: "tools/call"
        case .resourcesList: "resources/list"
        case .resourceTemplatesList: "resources/templates/list"
        case .resourcesRead: "resources/read"
        case .subscriptionsListen: "subscriptions/listen"
        case .resourcesSubscribe: "resources/subscribe"
        case .resourcesUnsubscribe: "resources/unsubscribe"
        case .promptsList: "prompts/list"
        case .promptsGet: "prompts/get"
        case .unsupported: "unsupported"
        case .unknown: "unknown"
        }
    }
}

/// Every notification method a client may send, as a closed set. A notification is never answered (3.6).
package enum MCPNotificationMethod: Sendable, Hashable, CaseIterable {
    /// `notifications/initialized` (legacy).
    case initialized
    /// `notifications/cancelled`.
    case cancelled
    /// `notifications/progress`.
    case progress
    /// `notifications/roots/list_changed` (legacy clients send it; Fabric ignores it).
    case rootsListChanged
    /// Anything else, a vendor notification included; logged with no bytes of its name.
    case unknownNotification

    /// The notification a method names.
    package init(name: String) {
        self =
            switch name {
            case "notifications/initialized": .initialized
            case "notifications/cancelled": .cancelled
            case "notifications/progress": .progress
            case "notifications/roots/list_changed": .rootsListChanged
            default: .unknownNotification
            }
    }
}
