package import FabricCore
package import FabricRichText
package import FabricSync
package import FabricTextLayout

/// What a cached layout depends on (ES 1.7.8; backbone CR-W3-8): the item's identity and content revision, the
/// column width, the style sheet's revision, which `details` blocks are open, the words emphasized in search and the edited mark. Equal keys produce equal layouts,
/// so a key's entry never needs revalidation; anything that changes the layout changes the key.
///
/// It lives here, beside the caches, because its item identity is FabricSync's `TimelineItemID` and FabricTextLayout
/// sits below FabricSync (CR-W3-8).
nonisolated package struct LayoutKey: Sendable, Hashable {
    /// The item.
    package let item: TimelineItemID
    /// The revision of its content.
    package let revision: ContentRevision
    /// The column width.
    package let width: LayoutWidth
    /// The style sheet's revision.
    package let style: StyleRevision
    /// Which `details` blocks are open.
    package let details: DetailsDisclosure
    /// Words emphasized in a search result, empty for an ordinary transcript row.
    package let highlightedWords: [String]
    /// The edge the transcript shares with the sender's name.
    package let alignmentDirection: TextDirection?
    /// Whether "(edited)" follows the text, which an edit that keeps the content the same still adds.
    package let edited: Bool

    /// A key from its parts.
    package init(
        item: TimelineItemID, revision: ContentRevision, width: LayoutWidth, style: StyleRevision, details: DetailsDisclosure,
        highlightedWords: [String] = [], alignmentDirection: TextDirection? = nil, edited: Bool = false
    ) {
        self.edited = edited
        self.item = item
        self.revision = revision
        self.width = width
        self.style = style
        self.details = details
        self.highlightedWords = highlightedWords
        self.alignmentDirection = alignmentDirection
    }
}

/// The revision of an item's laid-out content: equal for equal documents, different whenever an edit, a late
/// decryption or a redaction changed what is laid out.
nonisolated package struct ContentRevision: Sendable, Hashable {
    /// The document the layout is made from.
    private let document: RichDocument
    /// What its person pills read, in order: a name that arrives after the row was laid out changes the key, so the
    /// row is measured and typeset again with it (owner report R14).
    private let pills: [String]

    /// The revision of `document`, whose person pills read `pills`.
    package init(_ document: RichDocument, pills: [String] = []) {
        self.document = document
        self.pills = pills
    }
}

/// The rooms a cache entry belongs to: one account's room, main timeline or thread.
nonisolated package struct TimelineKey: Sendable, Hashable {
    /// The account.
    package let account: AccountKey
    /// The room.
    package let room: RoomId
    /// The timeline of the room.
    package let thread: ThreadSelection

    /// A key from its parts.
    package init(account: AccountKey, room: RoomId, thread: ThreadSelection) {
        self.account = account
        self.room = room
        self.thread = thread
    }
}
