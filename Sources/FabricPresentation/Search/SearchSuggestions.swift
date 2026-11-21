internal import FabricSearch

/// Message highlights shared by the search panel and transcript.
nonisolated package enum SearchSuggestionRules {
    /// The character ranges of a message's `text` that match a term of `query` where the message search matched it
    /// (`SearchMarkRule.message`): a word's beginning, never a fragment inside another word.
    package static func matchedRanges(in text: String, query: String) -> [Range<String.Index>] {
        SearchMarks.ranges(in: text, query: query, rule: .message)
    }
}
