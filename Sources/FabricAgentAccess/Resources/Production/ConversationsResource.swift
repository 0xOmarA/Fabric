internal import FabricJSON

/// `fabric://account/{account}/conversations` (agent access 9): the first page of `list_conversations`, listed per
/// granted account.
enum ConversationsResource: AccessResource {
    /// The template.
    static let template: StaticString = "fabric://account/{account}/conversations"
    /// The title.
    static let title: StaticString = "Conversations"
    /// `list_conversations`' JSON.
    static let mimeType = ResourceMIMEType.json
    /// Listed per granted account.
    static let listing = ResourceListingRule.listedPerAccount
    /// The kinds that reorder or change the list.
    static let changedBy: [EventKindName] = [
        MessageEvent.name, MentionEvent.name, InviteEvent.name, NewDirectChatEvent.name, ConversationRenamedEvent.name,
    ]
    /// The first page of `list_conversations` for the account.
    static let read = ResourceRead.mirroring(ListConversations.self) { values in ["account": .string(values["account"] ?? "")] }
}
