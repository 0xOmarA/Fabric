package import FabricCore

/// What a message is besides its text, for `has:` and `is:` and for ranking's marks (spec Q15, R10; search engine
/// options 4.3). Stored as `search_record.kinds`; each kind is also a field token, so a filter intersects inside the
/// index.
package enum SearchMessageKind: Int64, Sendable, Hashable, CaseIterable {
    /// The text holds a link.
    case link = 0
    /// A file is attached.
    case file = 1
    /// An image is attached.
    case image = 2
    /// Someone reacted to it; changes after indexing.
    case reaction = 3
    /// It is pinned in its conversation; changes after indexing.
    case pin = 4
    /// It is in a thread.
    case thread = 5
    /// Its conversation is a direct conversation.
    case direct = 6
    /// This person saved it; changes after indexing.
    case saved = 7
    /// This person sent it.
    case own = 8
    /// An `m.server_notice` message (DC 14.2).
    case serverNotice = 9
    /// It has an edit, decrypted or not: the conversation marks it edited, and search holds what the conversation
    /// shows (the original's text until the edit decrypts).
    case edited = 10
    /// The analyser stopped before the end of its text or shortened a token (too long, too many words, too many
    /// tokens): the coverage note counts these ("1 message is too long to search to its end.") through the field
    /// token, inside the index; which limit cut it is not kept. A rebuild writes it again from the text.
    case cut = 11

    /// Whether the kind can change after the message is indexed, which rewrites its field tokens (`setKinds`).
    package var changesAfterIndexing: Bool {
        switch self {
        case .reaction, .pin, .saved: true
        case .link, .file, .image, .thread, .direct, .own, .serverNotice, .edited, .cut: false
        }
    }
}

/// A set of `SearchMessageKind`, as `search_record.kinds` stores it (bit `kind.rawValue`).
package struct SearchMessageKinds: OptionSet, Sendable, Hashable {
    /// The stored bits.
    package let rawValue: Int64

    /// Kinds from stored bits.
    package init(rawValue: Int64) {
        self.rawValue = rawValue
    }

    /// The set holding exactly `kinds`.
    package init(_ kinds: [SearchMessageKind]) {
        rawValue = kinds.reduce(0) { $0 | (1 << $1.rawValue) }
    }

    /// Whether `kind` is in the set.
    package func contains(_ kind: SearchMessageKind) -> Bool {
        rawValue & (1 << kind.rawValue) != 0
    }

    /// The kinds in the set, in declaration order.
    package var kinds: [SearchMessageKind] {
        SearchMessageKind.allCases.filter(contains)
    }
}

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

/// The keys of `search_meta` (search engine options 4.3).
package enum SearchMetaKey: String, Sendable, CaseIterable {
    /// The system build whose word forms the stored tokens hold; a different running build recomputes them (4.6).
    case formsBuild
    /// The `AnalyzerRevision.fabric` that cut the stored tokens; a newer revision re-analyses in the background.
    case analyzer
    /// The last account-store commit whose search-file changes this file holds (the outbox's check, 4.4); the account
    /// store keeps the value it last saw (`SearchStateKey.appliedCommit`) and a mismatch at open rebuilds.
    case appliedCommit
    /// Whether the move from the blind index has filled this file (4.6).
    case built
    /// The commit the search file's database file holds every change up to: `appliedCommit` as read just before a
    /// pass of the file's log that copied every frame, so durable even under `synchronous = NORMAL` (the checkpointer
    /// records it; the writer deletes outbox rows only up to it).
    case checkpointedCommit
    /// Sealed page writes under this file's key, an integer the background checkpointer adds the file layer's count
    /// to after each pass of the file's log (DC 2.8.4), so a kill loses at most one pass's writes; the layer is
    /// registered with it (`sealedBefore`) and changes the key at 2^31.
    case sealedWrites
}

/// The keys of the account store's `search_state` (search engine options 4.6); a missing key takes its default.
package enum SearchStateKey: String, Sendable, CaseIterable {
    /// Which index answers queries: `SearchIndexGeneration`, default `blind`.
    case answering
    /// How far the move has filled the search file: the smallest document key copied, default none. A mirror: the
    /// move's own cursor is written in the search file's transaction with the batch it covers (search-switch.md 2).
    case buildCursor
    /// The salt of the search file whose move finished, written only after that file's commit is checkpointed; a
    /// file with another salt (a new file after damage, or after a key change's new file) or none is moved again,
    /// so no separate flag can outlive the file it was set for (search-switch.md 2). Default none.
    case moved
    /// The key generation the search file's pages are sealed under (DC 2.8.3), default 1.
    case generation
    /// The search file's salt: 16 random bytes drawn whenever a search file is created, so every file has its own
    /// key (DC 2.8.3; sealed-pages review, finding 8). No default: a missing salt means no search file yet.
    case salt
    /// The generation a key change is building the next file under (DC 2.8.9 step 2), default none.
    case pendingGeneration
    /// The salt of the file a key change is building, default none.
    case pendingSalt
    /// The generation before the last completed key change, default none: on open the owner tries the stored, the
    /// pending and the previous key against `search.sqlite` and `search.sqlite.next` (DC 2.8.9).
    case previousGeneration
    /// The salt before the last completed key change, default none.
    case previousSalt
    /// The search file's `appliedCommit` as this store last saw it; compared with the file's own at every open, and a
    /// mismatch rebuilds the search file (sealed-pages review, finding 6).
    case appliedCommit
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
