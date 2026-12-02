package import FabricCore
package import FabricSearch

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
    /// Whether the room has an identifiable title beyond its fallback.
    package let hasKnownName: Bool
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
        addresses: [String] = [], hasKnownName: Bool? = nil
    ) {
        self.hasKnownName = hasKnownName ?? (!name.isEmpty && name != room.rawValue)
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

nonisolated extension SearchMessagePreview {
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
