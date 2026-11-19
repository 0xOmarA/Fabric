package import FabricCore
package import FabricSearch

/// The search record of one message (`search_record`, search engine options 4.3): what search shows and what
/// opening a result needs, kept when eviction deletes the event (part D).
package struct SearchRecord: Sendable, Equatable {
    /// The document key: message time order, the FTS5 rowid.
    package let key: SearchDocKey
    /// The event.
    package let event: EventId
    /// Its conversation.
    package let room: RoomId
    /// Its sender.
    package let sender: UserId
    /// The root of its thread, when it is in one.
    package let threadRoot: EventId?
    /// What it is besides its text.
    package let kinds: SearchMessageKinds
    /// `event_effective.content_version` of the content indexed, so an edit or a late decryption is seen as new.
    package let contentVersion: [UInt8]
    /// The effective plain text (DC 14.2).
    package let text: UserText

    /// A record from its parts.
    package init(
        key: SearchDocKey, event: EventId, room: RoomId, sender: UserId, threadRoot: EventId?, kinds: SearchMessageKinds,
        contentVersion: [UInt8], text: UserText
    ) {
        self.key = key
        self.event = event
        self.room = room
        self.sender = sender
        self.threadRoot = threadRoot
        self.kinds = kinds
        self.contentVersion = contentVersion
        self.text = text
    }
}

/// What ranking knows about this person's use of conversations and people (spec R7, R8), read from the search file's
/// `use_conversation` and `use_person` once per query.
package struct UseFacts: Sendable, Equatable {
    /// This person.
    package let me: UserId
    /// Conversations this person wrote in during the last 30 days or opened on at least 3 of the last 14 days (R7).
    package let usedConversations: Set<RoomId>
    /// People this person has a direct conversation with or replied to in the last 30 days (R8).
    package let people: Set<UserId>

    /// Facts from their parts.
    package init(me: UserId, usedConversations: Set<RoomId>, people: Set<UserId>) {
        self.me = me
        self.usedConversations = usedConversations
        self.people = people
    }
}

/// One use the writer records (search engine options 4.4). Opening times are this Mac's own clock, kept only inside
/// the sealed search file, at most the last ten per conversation and person, gone at sign-out and when the person
/// clears recent searches (the lead's exception to Law 14, 2026-11-16).
package enum UseEvent: Sendable, Equatable {
    /// A conversation became the window's conversation (not a preview from search), at local `atMs`: its openings
    /// and its days opened (R7, R12).
    case openedConversation(RoomId, atMs: Int64)
    /// The person opened a person's profile or direct conversation, at local `atMs`.
    case openedPerson(UserId, atMs: Int64)
    /// The person sent a message in a conversation; `atMs` is its `origin_server_ts`.
    case sent(RoomId, atMs: Int64)
    /// The person replied to someone; `atMs` is the reply's `origin_server_ts`.
    case replied(to: UserId, atMs: Int64)
}

/// Which index answers queries during the move (search engine options 4.6).
package enum SearchIndexGeneration: Int64, Sendable, Hashable {
    /// The blind FTS5 index of `search` version 2 (DC 14.3).
    case blind = 1
    /// The sealed search file (`SearchFileModule`).
    case searchFile = 2
}

/// What an outbox row redoes (`search_outbox.change`).
package enum SearchOutboxChange: Int64, Sendable, Hashable {
    /// Write the record and its tokens at `content_version`.
    case upsert = 1
    /// Remove the record and its tokens (redaction).
    case removal = 2
    /// Remove every record of the conversation `search_outbox.room_id`, at once and for good: the person forgot it or
    /// lost the right to read it (leaving keeps its messages findable; the lead's decision of 2026-11-16).
    case conversationRemoval = 3
}
