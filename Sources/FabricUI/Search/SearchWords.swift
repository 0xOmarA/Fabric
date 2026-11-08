internal import FabricCore
package import FabricPresentation
internal import FabricSearch
internal import FabricStrings

/// The words the search surfaces show (DESIGN.md 3.6), from the strings, so the card, the panel and their checks read
/// the same text.
nonisolated package enum SearchWords {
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

    /// A conversation's name as a context line, the composer's placeholder and the scope write it: "#name" for a room.
    package static func conversationName(_ name: String, mark: SearchRoomMark) -> String {
        switch mark {
        case .publicRoom, .privateRoom: name.hasPrefix("#") ? name : "#\(name)"
        case .person, .space: name
        }
    }

    /// A message card's context line.
    package static func context(_ context: SearchCardContext) -> String {
        switch context {
        case .room(let name, _): name
        case .thread(let room): L10n.searchThreadIn(conversation: UserText(conversationName(room, mark: .publicRoom)))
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
        switch tab {
        case .all: L10n.searchNoResultsTitle()
        case .messages: L10n.searchNoMessages()
        case .conversations: L10n.searchNoConversations()
        case .files: L10n.searchNoFiles()
        }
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

    /// The scope control's segments: "Everywhere", and "In #name" when a conversation can be scoped.
    package static func scopeSegments(conversation: String?) -> [String] {
        [L10n.searchScopeEverywhere()] + (conversation.map { [L10n.searchScopeIn(conversation: UserText($0))] } ?? [])
    }
}
