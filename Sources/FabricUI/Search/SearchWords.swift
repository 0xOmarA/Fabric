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

    /// A conversation's name in search. Public rooms keep their leading number sign.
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
        case .room(_, .privateRoom): .person2
        case .room: .number
        case .thread: .textBubble
        case .direct: .bubbleLeft
        }
    }
}
