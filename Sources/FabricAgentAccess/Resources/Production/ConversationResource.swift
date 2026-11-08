internal import FabricCore
internal import FabricJSON
internal import FabricMCP

/// `fabric://account/{account}/conversation/{conversation}` (agent access 9): `get_conversation`'s output for one
/// conversation, reached only through its template; every kind of event in that conversation changes it.
enum ConversationResource: AccessResource {
    /// The template.
    static let template: StaticString = "fabric://account/{account}/conversation/{conversation}"
    /// The title.
    static let title: StaticString = "Conversation"
    /// `get_conversation`'s JSON.
    static let mimeType = ResourceMIMEType.json
    /// Reached through its template.
    static let listing = ResourceListingRule.templateOnly
    /// Every kind in the conversation.
    static let changedBy: [EventKindName] = [
        MessageEvent.name, MentionEvent.name, InviteEvent.name, NewDirectChatEvent.name, ConversationRenamedEvent.name, MembershipChangedEvent.name,
    ]
    /// `get_conversation` for the account and the room.
    static let read = ResourceRead.mirroring(GetConversation.self) { values in
        ["account": .string(values["account"] ?? ""), "conversation": .string(values["conversation"] ?? "")]
    }

    /// The canonical URIs an arrival in a conversation changes for `account`: the conversation's, and the account's
    /// conversation list (9's canonical form: every parameter percent-encoded as RFC 6570 simple expansion encodes it).
    static func touched(by arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        let user = URITemplate.percentEncode(account.rawValue)
        var touched = [ResourceURI(canonical: "fabric://account/\(user)/conversations")]
        if let room = arrival.room {
            touched.insert(ResourceURI(canonical: "fabric://account/\(user)/conversation/\(URITemplate.percentEncode(room.rawValue))"), at: 0)
        }
        return touched
    }
}
