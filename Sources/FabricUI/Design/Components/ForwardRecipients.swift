package import FabricCore
package import FabricPresentation
internal import Foundation

extension DisplayNames {
    /// A person can appear in both the DM and people sections. Only different
    /// accounts with the same visible name require an extra identifier.
    nonisolated package static func ambiguousPeople(_ entries: [(UserId, String)]) -> Set<UserId> {
        var first: [String: UserId] = [:]
        var ambiguous: Set<UserId> = []
        for (user, name) in entries {
            let nameKey = key(name)
            if let other = first[nameKey] {
                if other != user {
                    ambiguous.insert(other)
                    ambiguous.insert(user)
                }
            } else {
                first[nameKey] = user
            }
        }
        return ambiguous
    }
}

/// A conversation Forward… can send its copy to, as its search lists it: the room, the name the room list shows (told
/// apart from a namesake where one shares it), and what leads its row and its chip.
nonisolated package struct ForwardRecipient: Sendable, Equatable {
    /// What leads the recipient's row and chip.
    package enum Face: Sendable, Equatable {
        /// A person's conversation: their avatar.
        case person(UserId, photo: MxcUri?)
        /// A room: the sidebar's # or lock.
        case room(RoomAccessGlyph)
    }

    /// The conversation.
    package let room: RoomId
    /// Its name as the search lists it.
    package let name: String
    /// The handle or distinguishing room detail kept visible through selection.
    package let identity: String?
    /// What leads its row and chip.
    package let face: Face
    /// Whether it is the account's conversation with itself, which the list leads with as "Name (you)".
    package let own: Bool
    /// The presence dot after the name, Slack's for the account's own row.
    package let presence: PresenceMark?

    package init(room: RoomId, name: String, face: Face, identity: String? = nil, own: Bool = false, presence: PresenceMark? = nil) {
        self.room = room
        self.name = name
        self.face = face
        self.identity = identity
        self.own = own
        self.presence = presence
    }
}

/// Forward…'s search: which recipients a typed text finds, in the order the list shows them.
nonisolated package enum ForwardRecipientSearch {
    /// The recipients `text` finds among `recipients`: every one, in its order, for no text; otherwise those whose name
    /// starts with the text, then those with a word that starts with it, then those that hold it anywhere, each group in
    /// `recipients`' order, ignoring case and accents.
    package static func matching(_ text: String, in recipients: [ForwardRecipient]) -> [ForwardRecipient] {
        let wanted = fold(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !wanted.isEmpty else {
            return recipients
        }
        var ranked: [[ForwardRecipient]] = [[], [], [], []]
        for recipient in recipients {
            let name = fold(recipient.name)
            let handle: String
            if case .person(let user, _) = recipient.face {
                handle = fold(user.rawValue)
            } else {
                handle = ""
            }
            if handle == wanted || handle.dropFirst() == wanted {
                ranked[0].append(recipient)
            } else if name.hasPrefix(wanted) || handle.hasPrefix(wanted) || handle.dropFirst().hasPrefix(wanted) {
                ranked[1].append(recipient)
            } else if words(of: name).contains(where: { $0.hasPrefix(wanted) }) {
                ranked[2].append(recipient)
            } else if name.contains(wanted) || handle.contains(wanted) || recipient.identity.map({ fold($0).contains(wanted) }) == true {
                ranked[3].append(recipient)
            }
        }
        return ranked.flatMap(\.self)
    }

    /// `text` with case and accents folded away.
    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// The words of `name`, split at anything that is not a letter or a digit.
    private static func words(of name: String) -> [Substring] {
        name.split { !$0.isLetter && !$0.isNumber }
    }
}
