package import FabricCore
package import FabricSearch

/// The results card's tabs (DESIGN.md 3.6.3): All, Messages, Conversations and Files, never hidden; an empty tab reads
/// "0". There is no People tab and no filter beyond the tabs and the scope control.
nonisolated package enum SearchTab: Sendable, Hashable, CaseIterable {
    /// Every kind, grouped.
    case all
    /// Message cards.
    case messages
    /// Conversation rows.
    case conversations
    /// Photos, videos and documents.
    case files
}

/// Where a search looks (3.6.1): the whole account, or one conversation (Find in Conversation, or the results card's
/// scope control).
nonisolated package enum SearchScopeChoice: Sendable, Hashable {
    /// Every conversation of the window's account.
    case everywhere
    /// One conversation.
    case conversation(RoomId)

    /// The scope a query of this choice runs over.
    package var scope: SearchScope {
        switch self {
        case .everywhere: .account
        case .conversation(let room): .rooms(SearchRooms(single: room))
        }
    }
}

/// The mark a conversation draws (C64's tile, the context line's symbol): by the join rule, never by encryption.
nonisolated package enum SearchRoomMark: Sendable, Hashable {
    /// A room anyone may join: `number`.
    case publicRoom
    /// A room joined by invitation, knock or restriction: `lock`.
    case privateRoom
    /// A person's conversation (`ConversationFaces`: marked direct, or with no name or picture of its own and one other
    /// person, also after they left): the person's avatar, as the sidebar draws it.
    case person(UserId)
    /// A direct conversation of two or more others: its first other member's avatar, as the sidebar's glyph draws it.
    case group(UserId)
    /// A direct conversation whose person is not known yet: the neutral tile.
    case personNotKnown
    /// A space: its avatar.
    case space
}

/// The second line of a conversation row (C64).
nonisolated package enum SearchConversationLine: Sendable, Hashable {
    /// "Not encrypted · 48 members", with `shield.slash`.
    case notEncrypted(members: Int)
    /// "48 members" (an encrypted room, or one whose encryption is not settled).
    case members(Int)
    /// "12 members · matrix.example.net": a room on another server.
    case remote(members: Int, server: String)
    /// "Space · 6 conversations".
    case space(conversations: Int)
    /// "Invitation from Ava Chen".
    case invitation(from: String)
}

/// Whether the account is in a listed conversation (3.6.3: only joined and invited conversations are listed).
nonisolated package enum SearchMembership: Sendable, Hashable {
    /// Joined.
    case joined
    /// Invited.
    case invited
    /// Knocked, left, banned or never in it: never listed (Browse Public Rooms finds those, [S16]).
    case other
}

/// A conversation as search lists it, in the suggestions and on the Conversations tab.
nonisolated package struct SearchConversation: Sendable, Hashable {
    /// The room.
    package let room: RoomId
    /// The name the list shows.
    package let name: String
    /// Its mark.
    package let mark: SearchRoomMark
    /// The second line.
    package let line: SearchConversationLine
    /// Whether the account is in it.
    package let membership: SearchMembership
    /// Whether its messages are encrypted (`nil` while not settled).
    package let encrypted: Bool?
    /// The photo of the person `mark` names (their member event's), which takes their default avatar's place once
    /// decoded, as in the sidebar; nil without one.
    package let photo: MxcUri?
    /// Its addresses (`#name:server`), the canonical one first, by which the directory also offers it (DC 14.6).
    package let addresses: [String]

    /// A conversation of these facts.
    package init(
        room: RoomId, name: String, mark: SearchRoomMark, line: SearchConversationLine, membership: SearchMembership, encrypted: Bool?, photo: MxcUri? = nil,
        addresses: [String] = []
    ) {
        self.room = room
        self.name = name
        self.mark = mark
        self.line = line
        self.membership = membership
        self.encrypted = encrypted
        self.photo = photo
        self.addresses = addresses
    }

    /// The address a row shows beside the name for `query`: the first address whose local part has a word beginning
    /// with a typed word, when nothing in the name does, so a conversation the directory offered by its address shows
    /// what matched (DESIGN 3.6.2); nil when the name shows a match or no address matched.
    package func matchedAddress(for query: String) -> String? {
        guard SearchMarks.ranges(in: name, query: query, rule: .name).isEmpty else {
            return nil
        }
        return addresses.first { address in
            !SearchMarks.ranges(in: Self.localPart(of: address), query: query, rule: .name).isEmpty
        }
    }

    /// The local part of an address with its `#`: `#roadmap:example.org` gives "#roadmap".
    package static func localPart(of address: String) -> String {
        String(address.prefix { $0 != ":" })
    }
}

/// What a message card's context line names (C64).
nonisolated package enum SearchCardContext: Sendable, Hashable {
    /// `number` or `lock` and the room's name.
    case room(name: String, mark: SearchRoomMark)
    /// `text.bubble` and "Thread in #design-review", the room written as its mark says: "#name" for a public room, the
    /// padlock and the name for a private one.
    case thread(roomName: String, mark: SearchRoomMark)
    /// `bubble.left` and the person of a direct conversation.
    case direct(person: String)
}

/// The sender of a message card.
nonisolated package struct SearchSender: Sendable, Hashable {
    /// The user, when the store knows it.
    package let user: UserId?
    /// The name the room shows for them, or their user ID.
    package let name: String
    /// Their picture by the one picture rule (`RoomSummaryRead.memberAvatar`), which takes their default avatar's place
    /// once decoded, as in the conversation list and the timeline; nil for none.
    package let photo: MxcUri?

    /// A sender `user` named `name`, pictured by `photo`.
    package init(user: UserId?, name: String, photo: MxcUri? = nil) {
        self.user = user
        self.name = name
        self.photo = photo
    }
}

/// One message card [C64]: a hit with its context, sender, time and where it was found.
nonisolated package struct SearchMessageCard: Sendable, Equatable {
    /// The hit: its event, room, text, kind and emphasis.
    package let hit: SearchHit
    /// The context line.
    package let context: SearchCardContext
    /// The sender.
    package let sender: SearchSender
    /// The time, in `RelativeTimeStyle.listTime`.
    package let time: String
    /// Whether only the server found it: the "On Server" chip and "on server" in its VoiceOver label (SEARCH-08).
    package let onServer: Bool
    /// The words the card marks: the query's terms for a local hit, the server's highlights for a server hit.
    package let marks: [String]
    /// The timeline the event is in: a thread reply opens in its thread's view, as a notification of it does.
    package let thread: ThreadSelection

    /// A card of these facts.
    package init(
        hit: SearchHit, context: SearchCardContext, sender: SearchSender, time: String, onServer: Bool, marks: [String], thread: ThreadSelection = .main
    ) {
        self.hit = hit
        self.context = context
        self.sender = sender
        self.time = time
        self.onServer = onServer
        self.marks = marks
        self.thread = thread
    }

    /// The words `hit` marks for `query`: the server's highlights when the server listed them, else the query's terms
    /// as typed, a phrase in its quotes, which the marking parses as the search did (`SearchMarks`).
    package static func marks(of hit: SearchHit, query: String) -> [String] {
        switch hit.emphasis {
        case .queryTerms:
            return SearchMarks.marks(of: query)
        case .serverHighlights(let words):
            return words.map { $0.revealForDisplay() }
        }
    }
}

/// A file result (3.6.3's Files tab): a photo or video shown as a thumbnail, or a document row.
nonisolated package struct SearchFileResult: Sendable, Equatable {
    /// The event that carries it.
    package let event: EventId
    /// Its room.
    package let room: RoomId
    /// Its name.
    package let name: String
    /// What it is.
    package let kind: SearchFileKind
    /// The sender.
    package let sender: SearchSender
    /// The room's name, for a document's second line.
    package let roomName: String
    /// The short date, for a document's second line.
    package let date: String
    /// The media item, whose thumbnail a photo or video shows.
    package let media: MediaItem?
    /// The timeline the event is in: a file sent in a thread opens in its thread's view.
    package let thread: ThreadSelection

    /// A file of these facts.
    package init(
        event: EventId, room: RoomId, name: String, kind: SearchFileKind, sender: SearchSender, roomName: String, date: String, media: MediaItem? = nil,
        thread: ThreadSelection = .main
    ) {
        self.media = media
        self.thread = thread
        self.event = event
        self.room = room
        self.name = name
        self.kind = kind
        self.sender = sender
        self.roomName = roomName
        self.date = date
    }
}

/// The kind of a file result.
nonisolated package enum SearchFileKind: Sendable, Hashable {
    /// A photo or a video: a 96 pt thumbnail.
    case visual
    /// Any other file: a 52 pt row.
    case document
}

/// The coverage note, the first row of every tab (3.6.3); shown only while it has something to say.
nonisolated package struct SearchCoverageNote: Sendable, Hashable {
    /// "Encrypted conversations are searched on this Mac.": the scope holds an encrypted conversation.
    package let encryptedHere: Bool
    /// The conversations of the scope still being indexed.
    package let indexing: Int
    /// "Server results appear when you're back online.".
    package let offline: Bool

    /// A note of these parts.
    package init(encryptedHere: Bool, indexing: Int, offline: Bool) {
        self.encryptedHere = encryptedHere
        self.indexing = indexing
        self.offline = offline
    }

    /// Whether the note says anything.
    package var isEmpty: Bool {
        !encryptedHere && indexing == 0 && !offline
    }
}

/// The server search row (3.6.4's table).
nonisolated package enum SearchServerRow: Sendable, Hashable {
    /// "Search Older Messages on the Server"; disabled while offline.
    case offered(enabled: Bool)
    /// A spinner and "Searching the Server…".
    case searching
    /// "Couldn't search the server." with Try Again.
    case failed
    /// "No older messages found on the server.".
    case noneFound
}

/// The server's footnote under the server row.
nonisolated package enum SearchServerFootnote: Sendable, Hashable {
    /// "example.org searches the history of unencrypted conversations.".
    case searchesHistory(server: String)
    /// "example.org doesn't search older messages.".
    case doesNotSearch(server: String)
}

/// One row of the results list.
nonisolated package enum SearchListItem: Sendable, Equatable {
    /// The coverage note.
    case coverageNote(SearchCoverageNote)
    /// A group header of the All tab, with "Show All n" where the group is cut.
    case groupHeader(SearchTab, showAll: Int?)
    /// A conversation row.
    case conversation(SearchConversation)
    /// A row of photo and video thumbnails.
    case visuals([SearchFileResult])
    /// A document row.
    case document(SearchFileResult)
    /// A message card.
    case message(SearchMessageCard)
    /// A loading card (C38's skeleton).
    case skeleton
    /// The empty state of a tab: "No Results" on All, "No Messages", "No Conversations" or "No Files".
    case empty(SearchTab)
    /// The local index cannot answer: "Search isn't available right now." with Try Again.
    case unavailable
    /// The server search row.
    case serverRow(SearchServerRow)
    /// The server's footnote.
    case serverFootnote(SearchServerFootnote)
}

/// Where a query of the results card stands.
nonisolated package enum SearchPhase: Sendable, Equatable {
    /// Running; nothing listed yet.
    case loading
    /// The local index could not answer.
    case failed
    /// Listed: the message cards and the server search's progress.
    case listed([SearchMessageCard], ServerSearchProgress)
}

/// Whether and how the account searches its server (3.6.4's gating facts).
nonisolated package enum SearchServerReach: Sendable, Equatable {
    /// A full account on `server`.
    case full(server: String)
    /// A guest: no row and no footnote (DC 9.10).
    case guest
}

/// Everything the results card is built from.
nonisolated package struct SearchResultsInput: Sendable, Equatable {
    /// The query as typed.
    package let query: String
    /// Where the query stands.
    package let phase: SearchPhase
    /// The conversations matching the query (joined, invited and others; only the first two are listed).
    package let conversations: [SearchConversation]
    /// The files matching the query.
    package let files: [SearchFileResult]
    /// Whether the scope holds an encrypted conversation.
    package let encryptedInScope: Bool
    /// The conversations of the scope still being indexed.
    package let indexing: Int
    /// Whether the account is online.
    package let online: Bool
    /// Whether the account searches its server.
    package let server: SearchServerReach

    /// An input of these facts.
    package init(
        query: String, phase: SearchPhase, conversations: [SearchConversation], files: [SearchFileResult], encryptedInScope: Bool, indexing: Int,
        online: Bool, server: SearchServerReach
    ) {
        self.query = query
        self.phase = phase
        self.conversations = conversations
        self.files = files
        self.encryptedInScope = encryptedInScope
        self.indexing = indexing
        self.online = online
        self.server = server
    }
}

/// What the results card lists (DESIGN.md 3.6.3, 3.6.4, 3.6.6): each tab's count and rows, built from one input so the
/// card only draws them.
///
/// The All tab lists up to three conversations, one row of up to six files and every message card, newest first, then
/// the server row and its footnote; each other tab lists its own kind in full, the Messages tab ending with the server
/// row and footnote. The coverage note is the first row of every tab. Counts are of the results listed so far.
///
/// ```swift
/// let content = SearchResultsContent(input)
/// tabs.show(content.counts)
/// list.show(content.items(for: .all))
/// ```
nonisolated package struct SearchResultsContent: Sendable, Equatable {
    /// The most conversations the All tab lists.
    package static let allConversations = 3
    /// The most files the All tab lists, in one row.
    package static let allFiles = 6
    /// The most thumbnails in one row of the Files tab.
    package static let visualsPerRow = 6

    /// The input.
    package let input: SearchResultsInput
    /// The conversations listed: joined and invited only.
    package let conversations: [SearchConversation]

    /// The content of `input`.
    package init(_ input: SearchResultsInput) {
        self.input = input
        conversations = input.conversations.filter { $0.membership != .other }
    }

    /// The message cards listed so far.
    package var cards: [SearchMessageCard] {
        if case .listed(let cards, _) = input.phase { cards } else { [] }
    }

    /// Each tab's count: the results listed so far; All counts every kind.
    package var counts: [SearchTab: Int] {
        let messages = cards.count
        let files = input.files.count
        let rooms = conversations.count
        return [.all: messages + files + rooms, .messages: messages, .conversations: rooms, .files: files]
    }

    /// The coverage note, unless it has nothing to say.
    package var coverageNote: SearchCoverageNote? {
        let note = SearchCoverageNote(encryptedHere: input.encryptedInScope, indexing: input.indexing, offline: !input.online)
        return note.isEmpty ? nil : note
    }

    /// The server row and its footnote for the input (3.6.4's table): none for a guest, none while the server search is
    /// not offered (a scope of encrypted conversations only, or every history stored here).
    package var server: (row: SearchServerRow?, footnote: SearchServerFootnote?) {
        guard case .listed(_, let progress) = input.phase, case .full(let name) = input.server else {
            return (nil, nil)
        }
        let footnote = SearchServerFootnote.searchesHistory(server: name)
        switch progress {
        case .notOffered: return (nil, nil)
        case .offered, .more: return (.offered(enabled: input.online), footnote)
        case .searching: return (.searching, footnote)
        case .failed: return (.failed, footnote)
        case .finished: return (cards.contains(where: \.onServer) ? nil : .noneFound, footnote)
        case .unsupported: return (nil, .doesNotSearch(server: name))
        }
    }

    /// The rows of `tab`, top to bottom.
    package func items(for tab: SearchTab) -> [SearchListItem] {
        var items: [SearchListItem] = coverageNote.map { [.coverageNote($0)] } ?? []
        switch input.phase {
        case .loading:
            return items + Array(repeating: .skeleton, count: 3)
        case .failed:
            return items + [.unavailable]
        case .listed:
            break
        }
        switch tab {
        case .all: items += allRows()
        case .messages: items += messageRows(emptyAs: .messages)
        case .conversations: items += conversations.isEmpty ? [.empty(.conversations)] : conversations.map(SearchListItem.conversation)
        case .files: items += input.files.isEmpty ? [.empty(.files)] : fileRows(input.files)
        }
        return items
    }

    /// The All tab's groups, then the server row and footnote; "No Results" when nothing matched.
    private func allRows() -> [SearchListItem] {
        var rows: [SearchListItem] = []
        if !conversations.isEmpty {
            let cut = conversations.count > Self.allConversations ? conversations.count : nil
            rows.append(.groupHeader(.conversations, showAll: cut))
            rows += conversations.prefix(Self.allConversations).map(SearchListItem.conversation)
        }
        if !input.files.isEmpty {
            let cut = input.files.count > Self.allFiles ? input.files.count : nil
            rows.append(.groupHeader(.files, showAll: cut))
            rows += fileRows(Array(input.files.prefix(Self.allFiles)))
        }
        if !cards.isEmpty {
            rows.append(.groupHeader(.messages, showAll: nil))
            rows += cards.map(SearchListItem.message)
        }
        if rows.isEmpty {
            rows.append(.empty(.all))
        }
        return rows + serverRows()
    }

    /// The Messages tab's cards, then the server row and footnote.
    private func messageRows(emptyAs tab: SearchTab) -> [SearchListItem] {
        let rows: [SearchListItem] = cards.isEmpty ? [.empty(tab)] : cards.map(SearchListItem.message)
        return rows + serverRows()
    }

    /// The server row and the footnote, where offered.
    private func serverRows() -> [SearchListItem] {
        let server = server
        return [server.row.map(SearchListItem.serverRow), server.footnote.map(SearchListItem.serverFootnote)].compactMap { $0 }
    }

    /// Files as rows: thumbnails six to a row, documents one to a row, in the files' order.
    private func fileRows(_ files: [SearchFileResult]) -> [SearchListItem] {
        var rows: [SearchListItem] = []
        var visuals: [SearchFileResult] = []
        for file in files {
            switch file.kind {
            case .visual:
                visuals.append(file)
                if visuals.count == Self.visualsPerRow {
                    rows.append(.visuals(visuals))
                    visuals = []
                }
            case .document:
                if !visuals.isEmpty {
                    rows.append(.visuals(visuals))
                    visuals = []
                }
                rows.append(.document(file))
            }
        }
        if !visuals.isEmpty {
            rows.append(.visuals(visuals))
        }
        return rows
    }
}
