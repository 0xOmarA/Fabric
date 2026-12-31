internal import FabricCore
package import FabricComponents
package import FabricPresentation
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
    package static func conversationName(_ conversation: SearchConversation) -> String {
        guard conversation.hasKnownName else {
            return L10n.roomTitleUnnamed()
        }
        let name = conversationName(conversation.name, mark: conversation.mark)
        guard let address = conversation.addressLabel else { return name }
        return name + " · " + address.text
    }

    /// A known name in a direct conversation belongs to the other participants.
    static func directName(_ conversation: SearchConversation) -> UserText? {
        guard conversation.hasKnownName else { return nil }
        switch conversation.mark {
        case .person, .group: return UserText(conversationName(conversation))
        case .personNotKnown, .privateRoom, .publicRoom, .space: return nil
        }
    }

    static func scope(_ conversation: SearchConversation) -> String {
        if let address = conversation.addressLabel, !address.full.hasPrefix("!") {
            if case .person = conversation.mark { return L10n.searchDirectScope(conversation: UserText(address.text)) }
            return L10n.searchScopeIn(conversation: UserText(address.text))
        }
        if let name = directName(conversation) { return L10n.searchDirectScope(conversation: name) }
        return L10n.searchScopeIn(conversation: UserText(conversationName(conversation)))
    }

    /// A message card's context line.
    package static func context(_ context: SearchCardContext) -> String {
        switch context {
        case .room(let name, _): name
        case .thread(let room, let mark): L10n.searchThreadIn(conversation: UserText(conversationName(room, mark: mark)))
        case .direct(let person?): L10n.searchDirectMessageWith(person: UserText(person))
        case .direct(nil): L10n.activityInboxDirect()
        }
    }

    /// Slack's glyph before a card's conversation: a channel's number sign or a private room's lock, a room's thread's
    /// too after its words; none for a person's thread or a direct message, whose words say what they are.
    package static func contextGlyph(_ context: SearchCardContext) -> IconOutline? {
        switch context {
        case .room(_, .privateRoom), .thread(_, .privateRoom): .inlineLock
        case .room, .thread(_, .publicRoom): .channelFilled
        case .thread, .direct: nil
        }
    }

    /// The words a card draws before its glyph: "Thread in" for a room's thread, as Slack's "Thread in # design".
    package static func contextLead(_ context: SearchCardContext) -> String {
        switch context {
        case .thread(_, .publicRoom), .thread(_, .privateRoom): L10n.searchThreadInLead()
        case .room, .thread, .direct: ""
        }
    }

    /// The words a card draws after its glyph: a room's thread names its room as the room's own line does.
    package static func contextShown(_ context: SearchCardContext) -> String {
        switch context {
        case .thread(let room, .publicRoom), .thread(let room, .privateRoom): room.hasPrefix("#") ? String(room.dropFirst()) : room
        // Use the same short destination as the search field. The spoken label stays expanded.
        case .direct(let person?): L10n.searchDirectScope(conversation: UserText(person))
        case .room, .thread, .direct(nil): self.context(context)
        }
    }
}
