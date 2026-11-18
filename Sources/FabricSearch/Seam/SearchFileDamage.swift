package import FabricCore

/// Where the search file's damage goes (`docs/research/search-spec-proposal.md#the-search-engine-contract`): the hits the account store refused
/// as a page left the reader, which the writer re-indexes or deletes, and a page of the file that failed its seal,
/// after which a new file is started and moved. The wiring calls it with what the reader reported; the account runtime
/// implements it, as it implements `SearchDamageSink` for today's index.
package protocol SearchFileDamageSink: Sendable {
    /// The store refused these hits of a page: each event is planned again from what the store holds now.
    func refused(_ hits: [RefusedSearchHit]) async
    /// A page of the file failed its seal (`StoreFailure.io(code: 8202)`): the file is discarded and built again.
    func fileDamaged() async
}

/// A hit the account store did not vouch for, in the seam's own terms (the reader's `RefusedHit`).
package struct RefusedSearchHit: Sendable, Hashable {
    /// Its document key in the search file.
    package let key: SearchDocKey
    /// Its event, when the file holds its record.
    package let event: EventId?
    /// Why.
    package let reason: SearchRefusalReason

    /// A refused hit from its parts.
    package init(key: SearchDocKey, event: EventId?, reason: SearchRefusalReason) {
        self.key = key
        self.event = event
        self.reason = reason
    }
}

/// Why the account store refused a hit (the reader's `WithheldReason`, case for case).
package enum SearchRefusalReason: Sendable, Hashable, CaseIterable {
    /// The person never read the conversation: only invited or knocking, or unknown to the store.
    case notReadable
    /// The conversation was forgotten; its history is being deleted.
    case forgotten
    /// The store holds the event in another conversation than the record says.
    case otherConversation
    /// The store holds the event redacted.
    case deleted
    /// The store holds another version of the event's content.
    case otherVersion
    /// The store neither holds the event nor keeps a version of it.
    case notKept
    /// The file found the key but holds no record for it.
    case noRecord
}

/// A word of the index close to a typed one (T1, T2): the reader's `SearchCorrection` in the seam's terms.
package struct SearchSuggestedWord: Sendable, Hashable {
    /// The word as the index holds it.
    package let word: UserText
    /// How many messages hold it.
    package let messages: Int
    /// Its edit distance from the typed word.
    package let distance: Int

    /// A suggestion from its parts.
    package init(word: UserText, messages: Int, distance: Int) {
        self.word = word
        self.messages = messages
        self.distance = distance
    }
}

/// A clause the answering engine cannot run, named so the consumer shows what it cannot use (Q6): the reader's refusals.
package enum SearchUnsupported: Sendable, Hashable, CaseIterable {
    /// `mentions:`.
    case mentions
    /// `has:video`.
    case hasVideo
    /// `has:audio`.
    case hasAudio
    /// `has:poll`.
    case hasPoll
    /// `has:location`.
    case hasLocation
    /// A reaction with a given emoji.
    case emojiReaction
    /// `type:`.
    case typeFilter
    /// An exclusion inside an `OR`.
    case exclusionInsideOr
    /// A date inside an `OR`.
    case dateInsideOr
    /// A query of exclusions or dates only, with nothing to match.
    case nothingToMatch
    /// An excluded date range.
    case excludedDateRange
}
