internal import FabricCore
internal import FabricJSON
internal import FabricMCP

/// `fabric://account/{account}/events{?after}` (agent access 9): the account's events after the cursor `after`, or
/// none and a cursor from now without it, answered at once (`wait_for_events` with `timeout_seconds: 0`), so a re-read
/// after a reconnect continues exactly where the client left off. Listed per granted account without `after`.
enum EventsResource: AccessResource {
    /// The template.
    static let template: StaticString = "fabric://account/{account}/events{?after}"
    /// The title.
    static let title: StaticString = "Events"
    /// `wait_for_events`' JSON.
    static let mimeType = ResourceMIMEType.json
    /// Listed per granted account.
    static let listing = ResourceListingRule.listedPerAccount
    /// Every kind.
    static let changedBy: [EventKindName] = [
        MessageEvent.name, MentionEvent.name, InviteEvent.name, NewDirectChatEvent.name, ConversationRenamedEvent.name, DisplayNameChangedEvent.name,
        MembershipChangedEvent.name, MessagesMissingEvent.name,
    ]
    /// `wait_for_events` over the account, answering at once with at most 50 events.
    static let read = ResourceRead.mirroring(WaitForEvents.self, arguments: arguments(for:))

    /// The canonical URI a new event of `account` changes: the listed one, without a cursor (9's canonical form), which
    /// is the URI a client subscribes to; the hub names it for every event the read returns (8.6).
    static func touched(account: UserId) -> ResourceURI {
        ResourceURI(canonical: "fabric://account/\(URITemplate.percentEncode(account.rawValue))/events")
    }

    /// The wait of the template's values: the account, and the cursor when the URI carries one.
    private static func arguments(for values: [String: String]) -> JSONObject {
        var arguments: JSONObject = [
            "accounts": [.string(values["account"] ?? "")], "timeout_seconds": 0, "max_events": .number(JSONNumber(Int64(WaitForEvents.resourceEvents))),
        ]
        if let cursor = values["after"] {
            arguments["after"] = .string(cursor)
        }
        return arguments
    }
}
