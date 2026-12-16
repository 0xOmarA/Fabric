internal import FabricCore
internal import FabricJSON
internal import FabricMCP
internal import FabricProtocol
internal import FabricStore
internal import FabricSync

/// `list_conversations` (agent access 15.2): the account's conversations, joined ones and invitations waiting for an
/// answer, in the order Fabric's sidebar shows them (invitations first), with unread counts and the latest message's
/// preview, through `ConversationListing`, which applies the grant's room filter inside its read (4.10). A `query` is
/// matched on this Mac against conversation and member names and never sent to a server. Spaces are listed only with
/// `filter: all`, with no preview. The latest message names its sender and time; a preview the store holds sealed or
/// undecryptable, or one sent from a device its owner has not cross-signed, is absent, with `decryption` set.
enum ListConversations: PagedTool {
    /// The listing's filters.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// Which conversations to list.
        let filter: ConversationFilter
        /// Text matched on this Mac against conversation and member names.
        let query: SearchText?
        /// Whether to include the latest message's preview.
        let includePreview: Bool

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:filter:query:includePreview:), .account(\.account),
            Field("filter", \.filter, doc: "Which conversations: all (the default), unread, direct, groups, invites, favourites or low_priority.", default: ConversationFilter.all),
            Field("query", \.query, doc: "Text matched on this Mac against conversation and member names; never sent to a server.", rule: .length(1...100)),
            Field("include_preview", \.includePreview, doc: "Whether to include the latest message's preview; true by default.", default: true))
    }

    /// The item.
    typealias Item = ListedConversation
    /// The position.
    typealias Position = ConversationListPosition

    /// The wire name.
    static let name: ToolName = "list_conversations"
    /// The title.
    static let title: StaticString = "List Conversations"
    /// What the model reads.
    static let description: ToolDescription =
        "List the user's conversations, joined ones and invitations waiting for an answer, in the order Fabric's sidebar shows them, with unread counts. Use filter to narrow and next_cursor for more; a conversation can move between pages, so rely on its id. Use the id with read_messages, get_conversation or send_message."
    /// Read Only.
    static let scope = ScopeRule<Input>.read
    /// Reads conversations.
    static let effect = ToolEffect.reads
    /// Thirty a page unless the call asks, at most a hundred.
    static let pageSize = PageSize(standard: 30, maximum: 100)

    /// The longest preview a result carries.
    static let previewCharacters = 140

    /// One page of the listing from `position` (the start when `nil`).
    static func page(_ input: Input, after position: ConversationListPosition?, limit: ToolPageLimit, _ context: QueryContext) async throws(ToolError)
        -> PageResult<ListedConversation, NoSummary, ConversationListPosition>
    {
        let listing = try await context.account().read(ConversationListing.self)
        let page: ListingPage
        do throws(StoreFailure) {
            page = try await listing.page(
                after: position.map { ListingPosition(sortKey: $0.sortKey) }, limit: limit.count, filter: input.filter, matching: input.query?.userText)
        } catch {
            throw ToolError(store: error)
        }
        let linked = Set(page.conversations.filter { $0.latestEvent != nil }.map(\.room))
        let model = try await context.account().read(MessageLinkServers.self)
        let servers: [RoomId: [ServerName]]
        do throws(StoreFailure) {
            servers = input.includePreview ? try await model.via(of: linked) : [:]
        } catch {
            throw ToolError(store: error)
        }
        let entries = page.conversations.map { facts in
            PageEntry(
                item: item(facts, preview: input.includePreview, via: servers[facts.room] ?? []), position: ConversationListPosition(sortKey: facts.position.sortKey))
        }
        return PageResult(entries: entries, summary: nil, continuation: page.more ? .more : .end)
    }

    /// One conversation as the result shows it.
    private static func item(_ facts: ListedConversationFacts, preview: Bool, via: [ServerName]) -> ListedConversation {
        let kind: ConversationKindValue = facts.isSpace ? .space : facts.direct ? .direct : .group
        var last: LastMessage?
        if preview, !facts.isSpace {
            let link = facts.latestEvent.flatMap { MessageLink.of($0, in: facts.room, via: via) }
            let sender = facts.latestSent?.sender
            let at = facts.latestSent?.at.milliseconds
            let unverified = facts.latestSent?.unverifiedDevice == true
            switch facts.preview {
            case .text where unverified, .media where unverified:
                last = LastMessage(event: facts.latestEvent, link: link, sender: sender, textPreview: nil, at: at, decryption: .unverifiedDevice)
            case .text(let text):
                last = LastMessage(event: facts.latestEvent, link: link, sender: sender, textPreview: UntrustedText.cut(text, to: previewCharacters).text, at: at, decryption: nil)
            case .undecryptable:
                last = LastMessage(event: facts.latestEvent, link: link, sender: sender, textPreview: nil, at: at, decryption: .pending)
            case .media, .redacted, .none:
                last = nil
            }
        }
        return ListedConversation(
            id: facts.room, name: UntrustedText(roomName: facts.name), kind: kind, membership: facts.membership == .invited ? .invited : .joined,
            encrypted: facts.encrypted, unread: UnreadCounts(messages: facts.unread.messages, mentions: facts.unread.mentions),
            lastActivityAt: facts.activity?.milliseconds, lastMessage: last, directWith: facts.directWith, invitedBy: facts.invitedBy,
            tags: facts.tags.map { UntrustedText(UserText($0.wireValue)) })
    }
}

extension ConversationFilter: SchemaEnumValue {}

/// One conversation of `list_conversations`.
struct ListedConversation: PageItem, ToolOutput, Hashable {
    /// The room.
    let id: RoomId
    /// Its name as the sidebar shows it.
    let name: UntrustedText
    /// A direct chat, a group or a space.
    let kind: ConversationKindValue
    /// Joined, or an invitation.
    let membership: ListedMembership
    /// Whether it is encrypted.
    let encrypted: Bool
    /// Its unread counts.
    let unread: UnreadCounts
    /// When it last had activity, in milliseconds since 1970 on its server's clock.
    let lastActivityAt: Int64?
    /// The latest message's preview.
    let lastMessage: LastMessage?
    /// The other person of a direct chat.
    let directWith: UserId?
    /// Who sent the invitation.
    let invitedBy: UserId?
    /// Its tags.
    let tags: [UntrustedText]

    /// The page member.
    static let pageMember: FieldName = "conversations"
    /// The shape.
    static let shape = ObjectShape(
        ListedConversation.init(id:name:kind:membership:encrypted:unread:lastActivityAt:lastMessage:directWith:invitedBy:tags:),
        Field("id", \.id, doc: "The room ID; pass it as conversation to other tools."),
        Field("name", \.name, doc: "The conversation's name as Fabric's sidebar shows it."),
        Field("kind", \.kind, doc: "direct, group or space."), Field("membership", \.membership, doc: "joined, or invited for an invitation."),
        Field("encrypted", \.encrypted, doc: "Whether messages are end-to-end encrypted."), Field("unread", \.unread, doc: "Unread counts."),
        Field("last_activity_at", \.lastActivityAt, doc: "When it last had activity, in milliseconds since 1970."),
        Field("last_message", \.lastMessage, doc: "The latest message's preview, when there is one to show."),
        Field("direct_with", \.directWith, doc: "The other person of a direct chat."),
        Field("invited_by", \.invitedBy, doc: "Who invited you, for an invitation."), Field("tags", \.tags, doc: "The conversation's tags."))
}

/// A conversation's kind.
enum ConversationKindValue: String, SchemaEnumValue {
    /// A direct chat.
    case direct
    /// A group conversation.
    case group
    /// A space.
    case space
}

/// The account's membership of a listed conversation.
enum ListedMembership: String, SchemaEnumValue {
    /// Joined.
    case joined
    /// Invited.
    case invited
}

/// A conversation's unread counts.
struct UnreadCounts: ToolOutput, Hashable {
    /// Unread messages.
    let messages: Int64
    /// Unread mentions of the user.
    let mentions: Int64

    /// The shape.
    static let shape = ObjectShape(
        UnreadCounts.init(messages:mentions:), Field("messages", \.messages, doc: "Unread messages."),
        Field("mentions", \.mentions, doc: "Unread messages that mention the user."))
}

/// The preview of a conversation's latest message.
struct LastMessage: ToolOutput, Hashable {
    /// The message.
    let event: EventId?
    /// A matrix.to link to it, the window's Copy Link's.
    let link: PermalinkText?
    /// Who sent it.
    let sender: UserId?
    /// Its text, cut at 140 characters.
    let textPreview: UntrustedText?
    /// When it was sent, in milliseconds since 1970 on its server's clock.
    let at: Int64?
    /// Why there is no text.
    let decryption: DecryptionValue?

    /// The shape.
    static let shape = ObjectShape(
        LastMessage.init(event:link:sender:textPreview:at:decryption:), Field("event_id", \.event, doc: "The message's event ID."),
        Field("link", \.link, doc: "A matrix.to link to the message, as Fabric's Copy Link writes it; get_message reads it back."),
        Field("sender", \.sender, doc: "Who sent it."), Field("text_preview", \.textPreview, doc: "The message's text, cut at 140 characters."),
        Field("at", \.at, doc: "When it was sent, in milliseconds since 1970."),
        Field(
            "decryption", \.decryption,
            doc: "pending while the message cannot be decrypted yet, unverified_device when it was sent from a device its owner has not verified; it then has no text."))
}

/// Why a message carries no text (agent access 15.4).
package enum DecryptionValue: String, SchemaEnumValue {
    /// Its key has not arrived.
    case pending
    /// It cannot be decrypted.
    case failed
    /// It was sent from a device its owner has not verified.
    case unverifiedDevice = "unverified_device"
}

/// Where the next page of the listing starts: the room list's sort key of the last conversation returned.
struct ConversationListPosition: TokenState, Hashable {
    /// The sort key's bytes.
    let sortKey: [UInt8]

    /// A position.
    init(sortKey: [UInt8]) {
        self.sortKey = sortKey
    }

    /// Decodes `{"key"}`, the sort key in lower-case hex.
    init(json: JSONView) throws(JSONDecodingError) {
        let text = try json.decode(String.self, at: "key")
        guard let bytes = Hexadecimal.decode(text) else {
            throw JSONDecodingError(.unrecognized)
        }
        sortKey = bytes
    }

    /// Encodes `{"key"}`.
    func jsonValue() -> JSONValue {
        ["key": .string(Hexadecimal.encode(sortKey))]
    }
}
