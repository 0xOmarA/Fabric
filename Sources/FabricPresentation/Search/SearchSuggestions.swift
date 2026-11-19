package import FabricCore
internal import FabricRichText
internal import FabricSearch
internal import Foundation

/// One row of the suggestions panel while the field holds text (DESIGN.md 3.6.2).
nonisolated package enum SearchSuggestion: Sendable, Hashable {
    /// "Go to message" (`link`): the query is a link to a message, a conversation or a person (`PastedLink`).
    case openLink(PastedLink)
    /// "Open #room:server" (`number`): the query parses as a room address.
    case openAddress(RoomAlias)
    /// "Message @user:server" (`bubble.left`): the query parses as a user ID.
    case messagePerson(UserId)
    /// The query row: `magnifyingglass`, the query, then "Search messages, conversations and files". Return on it opens
    /// the results card.
    case query(String)
    /// A matching conversation, which opens as the window's conversation.
    case conversation(SearchConversation)
    /// A person, one this Mac knows or one of the homeserver's user directory (`SearchPeopleLookup`): their profile
    /// opens.
    case person(SearchPerson)
}

/// A recent photo of the focused, empty panel: a thumbnail with its sender's avatar at the top trailing corner.
nonisolated package struct SearchPhoto: Sendable, Equatable {
    /// The event that carries it.
    package let event: EventId
    /// Its room.
    package let room: RoomId
    /// The sender.
    package let sender: SearchSender
    /// The image message as the timeline reads it: its thumbnail and original, which Quick Look opens.
    package let media: MediaItem?

    /// A photo of these facts.
    package init(event: EventId, room: RoomId, sender: SearchSender, media: MediaItem?) {
        self.event = event
        self.room = room
        self.sender = sender
        self.media = media
    }
}

/// What the suggestions panel shows.
nonisolated package enum SearchSuggestionsContent: Sendable, Equatable {
    /// No panel: the field is not focused, or it is focused and empty with neither recents nor photos.
    case hidden
    /// Focused and empty: "Recent Conversations" (up to six) and "Recent Photos" (one row of six, or four rows once Show
    /// More grows the section). An empty section is left out.
    case recents([SearchConversation], photos: [SearchPhoto], photosExpanded: Bool)
    /// With text: the parsed address first, then the query row, then up to eight conversations.
    case typing([SearchSuggestion])

    /// The rows a keyboard selection moves through: the conversations of the recents, or every typed row.
    package var selectableCount: Int {
        switch self {
        case .hidden: 0
        case .recents(let recents, _, _): recents.count
        case .typing(let rows): rows.count
        }
    }
}

/// The rules of the suggestions panel (3.6.2): what it shows for the field's text and scope.
///
/// ```swift
/// let content = SearchSuggestionRules.content(text: "#design:example.org", scoped: false, recents: recents, photos: [],
///     photosExpanded: false, matches: matches, canMessage: { _ in true })
/// ```
nonisolated package enum SearchSuggestionRules {
    /// The most recent conversations listed.
    package static let recentLimit = 6
    /// The photos of the collapsed section.
    package static let photoRow = 6
    /// The photos of the grown section.
    package static let photoLimit = 24
    /// The most people listed while typing, after the conversations.
    package static let peopleLimit = 5
    /// The most conversations listed while typing.
    package static let conversationLimit = 8

    /// What the panel shows for `text`: a scoped search (Find in Conversation) lists only the query row; otherwise the
    /// parsed address (when `canMessage` allows it for a person), the query row and the joined and invited matches.
    package static func content(
        text: String, scoped: Bool, recents: [SearchConversation], photos: [SearchPhoto], photosExpanded: Bool, matches: [SearchConversation],
        canMessage: (UserId) -> Bool, people: [SearchPerson] = []
    ) -> SearchSuggestionsContent {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let listed = Array(recents.prefix(recentLimit))
            let shown = Array(photos.prefix(photosExpanded ? photoLimit : photoRow))
            return listed.isEmpty && shown.isEmpty ? .hidden : .recents(listed, photos: shown, photosExpanded: photosExpanded)
        }
        if scoped {
            return .typing([.query(trimmed)])
        }
        var rows: [SearchSuggestion] = []
        if let address = address(of: trimmed, canMessage: canMessage) {
            rows.append(address)
        }
        rows.append(.query(trimmed))
        rows += matches.filter { $0.membership != .other }.prefix(conversationLimit).map(SearchSuggestion.conversation)
        rows += people.prefix(peopleLimit).map(SearchSuggestion.person)
        return .typing(rows)
    }

    /// The address row of `text`: a link to a message, a conversation or a person offers to go there; a room address
    /// offers to open it; a user ID offers to message them, unless
    /// `canMessage` refuses (a guest with no direct conversation with them). A text longer than any link
    /// (`PastedLink.maximumLength`) offers none, and is not read.
    package static func address(of text: String, canMessage: (UserId) -> Bool) -> SearchSuggestion? {
        guard !PastedLink.isTooLong(text), text.contains(":"), !text.contains(where: \.isWhitespace) else {
            return nil
        }
        if let link = PastedLink(text) {
            return .openLink(link)
        }
        if text.hasPrefix("#"), let alias = try? RoomAlias(text) {
            return .openAddress(alias)
        }
        if text.hasPrefix("@"), let user = try? UserId(text), canMessage(user) {
            return .messagePerson(user)
        }
        return nil
    }

    /// The character ranges of a message's `text` that match a term of `query` where the message search matched it
    /// (`SearchMarkRule.message`): a word's beginning, never a fragment inside another word.
    package static func matchedRanges(in text: String, query: String) -> [Range<String.Index>] {
        SearchMarks.ranges(in: text, query: query, rule: .message)
    }

    /// The character ranges of a conversation's or a person's `name` that match a term of `query` as the directories
    /// match it (`SearchMarkRule.name`): every term at a word's beginning.
    package static func matchedNameRanges(in name: String, query: String) -> [Range<String.Index>] {
        SearchMarks.ranges(in: name, query: query, rule: .name)
    }
}
