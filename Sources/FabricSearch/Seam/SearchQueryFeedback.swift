package import FabricCore

/// An indexed word close to the one typed (T1, T2).
package struct SearchSuggestedWord: Sendable, Hashable {
    /// The word as the index holds it.
    package let word: UserText
    /// How many messages hold it.
    package let messages: Int
    /// Its edit distance from the typed word. An adjacent swap counts as one edit.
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
