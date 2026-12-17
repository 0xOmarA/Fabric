package import FabricCore

/// The search record of one message (`search_record`, search engine options 4.3): what search shows and what
/// opening a result needs after verification against the event.
package struct SearchRecord: Sendable, Equatable {
    /// The document key: message time order, the FTS5 rowid.
    package let key: SearchDocKey
    package let event: EventId
    /// Its conversation.
    package let room: RoomId
    package let sender: UserId
    /// The root of its thread, when it is in one.
    package let threadRoot: EventId?
    /// What it is besides its text.
    package let kinds: SearchMessageKinds
    /// `event_effective.content_version` of the content indexed, so an edit or a late decryption is seen as new.
    package let contentVersion: [UInt8]
    /// The effective plain text (DC 14.2).
    package let text: UserText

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

/// Recent sends and direct contacts used to rank the current account's results.
package struct UseFacts: Sendable, Equatable {
    /// This person.
    package let me: UserId
    /// Conversations this person wrote in during the last 30 days (R7).
    package let usedConversations: Set<RoomId>
    /// People this person has a direct conversation with (R8).
    package let people: Set<UserId>

    /// Facts from their parts.
    package init(me: UserId, usedConversations: Set<RoomId>, people: Set<UserId>) {
        self.me = me
        self.usedConversations = usedConversations
        self.people = people
    }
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
