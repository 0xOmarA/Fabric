internal import FabricCore
package import FabricPresentation
internal import FabricSearch
internal import FabricStrings

/// The words the search surfaces show (DESIGN.md 3.6), from the strings, so the card, the panel and their checks read
/// the same text.
nonisolated package enum SearchWords {
    /// The words of the row that opens a pasted link: "Go to message", "Go to conversation", "Go to profile".
    package static func goTo(_ link: PastedLink) -> String {
        switch link {
        case .message: L10n.searchGoToMessage()
        case .conversation: L10n.searchGoToConversation()
        case .person: L10n.searchGoToProfile()
        }
    }

    /// The tab's label.
    package static func tab(_ tab: SearchTab) -> String {
        switch tab {
        case .all: L10n.searchTabAll()
        case .messages: L10n.searchTabMessages()
        case .conversations: L10n.searchTabConversations()
        case .files: L10n.searchTabFiles()
        }
    }

    /// The coverage note's sentences (3.6.3).
    package static func note(_ note: SearchCoverageNote) -> String {
        var sentences: [String] = []
        if note.encryptedHere {
            sentences.append(L10n.searchCoverageEncrypted())
            if note.indexing == 1 {
                sentences.append(L10n.searchCoverageIndexingOne())
            } else if note.indexing > 1 {
                sentences.append(L10n.searchCoverageIndexingMany(count: note.indexing))
            }
        } else if note.indexing == 1 {
            sentences.append(L10n.searchCoverageConversationIndexingOne())
        } else if note.indexing > 1 {
            sentences.append(L10n.searchCoverageConversationsIndexingMany(count: note.indexing))
        }
        if note.offline {
            sentences.append(L10n.searchCoverageOffline())
        }
        return sentences.joined(separator: " ")
    }

    /// A member count: "1 member", "48 members".
    package static func members(_ count: Int) -> String {
        count == 1 ? L10n.searchMembersOne() : L10n.searchMembersMany(count: count)
    }

    /// A conversation row's second line.
    package static func line(_ line: SearchConversationLine) -> String {
        switch line {
        case .notEncrypted(let count): "\(L10n.searchNotEncrypted()) · \(members(count))"
        case .members(let count): members(count)
        case .remote(let count, let server): "\(members(count)) · \(server)"
        case .space(let count): L10n.searchSpaceConversations(count: count)
        case .invitation(let inviter): L10n.searchInvitationFrom(inviter: UserText(inviter))
        }
    }

    /// A conversation's name as a context line, the composer's placeholder and the scope write it: "#name" for a room
    /// anyone may join; a private room's name alone, its padlock drawn before it (`SearchScopeName`); a person's or a
    /// space's name alone.
    package static func conversationName(_ name: String, mark: SearchRoomMark) -> String {
        switch mark {
        case .publicRoom: name.hasPrefix("#") ? name : "#\(name)"
        case .privateRoom, .person, .group, .personNotKnown, .space: name
        }
    }

    /// The sidebar's name or the neutral form while the store has only an ID.
    static func conversationName(_ conversation: SearchConversation) -> String {
        guard !conversation.name.isEmpty, !conversation.name.hasPrefix("!") else {
            return L10n.searchUnnamedConversation()
        }
        return conversationName(conversation.name, mark: conversation.mark)
    }

    /// A message card's context line.
    package static func context(_ context: SearchCardContext) -> String {
        switch context {
        case .room(let name, _): name
        case .thread(let room, let mark): L10n.searchThreadIn(conversation: UserText(conversationName(room, mark: mark)))
        case .direct(let person): person
        }
    }

    /// The symbol of a context line.
    package static func contextSymbol(_ context: SearchCardContext) -> SymbolName {
        switch context {
        case .room(_, .privateRoom): .lock
        case .room: .number
        case .thread: .textBubble
        case .direct: .bubbleLeft
        }
    }

    /// The server row's title, or nil where the row shows a state of its own.
    package static func serverRow(_ row: SearchServerRow) -> String {
        switch row {
        case .offered: L10n.searchOnServer()
        case .searching: L10n.searchSearchingServer()
        case .failed: L10n.searchServerFailedRow()
        case .noneFound: L10n.searchNoOlderMessages()
        }
    }

    /// The server's footnote.
    package static func footnote(_ footnote: SearchServerFootnote) -> String {
        switch footnote {
        case .searchesHistory(let server): L10n.searchServerFootnote(server: server)
        case .doesNotSearch(let server): L10n.searchServerUnsupported(server: server)
        }
    }

    /// The title of a tab's empty state.
    package static func empty(_ tab: SearchTab) -> String {
        // Slack says "Nothing turned up" whichever kind of result was asked for (`states/070`).
        L10n.searchNoResultsTitle()
    }

    /// The result count VoiceOver announces.
    package static func count(_ count: Int) -> String {
        count == 1 ? L10n.searchResultCountOne() : L10n.searchResultCountMany(count: count)
    }

    /// What VoiceOver reads for a message card: context, sender, time, body, then "on server" where it applies.
    package static func spoken(_ card: SearchMessageCard) -> String {
        var parts = [context(card.context), card.sender.name, card.time, card.hit.text.revealForDisplay()]
        if card.onServer {
            parts.append(L10n.searchOnServerSpoken())
        }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The title of the results card.
    package static func title(query: String) -> String {
        L10n.searchResultsTitle(query: UserText(query))
    }

    /// The scope control's segments: "Everywhere", and "In #name" when a conversation can be scoped (a private room's
    /// padlock is drawn before its name, not written).
    package static func scopeSegments(conversation: SearchScopeName?) -> [String] {
        [L10n.searchScopeEverywhere()] + (conversation.map { [L10n.searchScopeIn(conversation: UserText($0.text))] } ?? [])
    }
}

/// A conversation as search's scope names it (3.6.2, 3.6.3): its name and the glyph its sidebar row and its composer's
/// placeholder lead with, so the field's placeholder and trailing label and the results' scope control name a public
/// room "#name", a private room with its padlock before the name, and a person by name alone.
nonisolated package struct SearchScopeName: Sendable, Hashable {
    /// The name the list shows.
    package let name: String
    /// The room's glyph; nil for a one-to-one conversation.
    package let glyph: ComposerRoomGlyph?

    /// A scope name of these parts.
    package init(name: String, glyph: ComposerRoomGlyph?) {
        self.name = name
        self.glyph = glyph
    }

    /// The words: "#name" for a room anyone may join, the name alone otherwise.
    package var text: String {
        glyph == .number && !name.hasPrefix("#") ? "#\(name)" : name
    }

    /// Whether the padlock is drawn before the name.
    package var isPrivate: Bool {
        glyph == .lock
    }
}
