package import FabricCore
package import FabricSearch
package import FabricSync
package import Foundation

/// The corpus `SearchStandInSource` searches: people, conversations and messages of a generated company, with the
/// corrections and ranking bound a test or render chooses. Nothing in it is anyone's real chat.
nonisolated package struct SearchStandInCorpus: Sendable {
    /// The account searching.
    package let me: UserId
    /// The people this account knows.
    package let people: [SearchStandInPerson]
    /// The conversations.
    package let rooms: [SearchStandInRoom]
    /// The messages.
    package let messages: [SearchStandInMessage]
    /// Each message's words, read once.
    let words: [[StandInWords.Word]]
    /// Whether every match was ranked, as each page says.
    package var ranked: SearchRankingBound
    /// Typing mistakes and their corrections, lowercased.
    package var corrections: [String: String]
    /// The calendar dates are read in.
    package let calendar: Calendar

    /// A corpus of these parts.
    package init(
        me: UserId, people: [SearchStandInPerson], rooms: [SearchStandInRoom], messages: [SearchStandInMessage], ranked: SearchRankingBound = .everyMatch,
        corrections: [String: String] = [:], calendar: Calendar
    ) {
        self.me = me
        self.people = people
        self.rooms = rooms
        self.messages = messages
        words = messages.map { StandInWords.words(in: $0.text) }
        self.ranked = ranked
        self.corrections = corrections
        self.calendar = calendar
    }

    /// The person `value` names: `me`, a user ID, `@local`, or a display name.
    func person(named value: String) -> SearchStandInPerson? {
        if value == "me" {
            return people.first { $0.user == me }
        }
        if let exact = people.first(where: { $0.user.rawValue == value }) {
            return exact
        }
        if value.hasPrefix("@") {
            let local = value.dropFirst()
            let found = people.filter { $0.user.rawValue.dropFirst().split(separator: ":").first.map(String.init) == String(local) }
            return found.count == 1 ? found.first : nil
        }
        let found = people.filter { $0.name.compare(value, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        return found.count == 1 ? found.first : nil
    }

    /// The people closest to `value`: those whose name starts as it does.
    func closestPeople(to value: String) -> [SearchFacetValue] {
        let start = value.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "@")).prefix(2)
        return people.filter { $0.name.lowercased().hasPrefix(start) }
            .map { SearchFacetValue(value: $0.user.rawValue, name: $0.name, mark: .person($0.user), recent: false) }
    }

    /// The conversation `value` names: `#alias`, `#alias:server`, a room ID or a name.
    func roomMatching(_ value: String) -> SearchStandInRoom? {
        rooms.first { room in
            room.room.rawValue == value || room.clause == value || "#\(room.alias)" == value
                || room.name.compare(value, options: [.caseInsensitive]) == .orderedSame
        }
    }

    /// The conversation `room`.
    func room(_ room: RoomId) -> SearchStandInRoom? {
        rooms.first { $0.room == room }
    }

    /// The day `value` names: `2026-11-16`, `today`, `yesterday`.
    func day(_ value: String) -> Date? {
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else {
            return nil
        }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// `user` as a card names them.
    func sender(of user: UserId) -> SearchSender {
        let person = people.first { $0.user == user }
        return SearchSender(user: user, name: person?.name ?? user.rawValue, photo: person?.photo)
    }

    /// `message` as a message hit of `match`.
    func result(of message: SearchStandInMessage, match: StandInMatch) -> SearchMessageResult {
        let place = room(message.room)
        let context: SearchCardContext
        if let direct = place?.direct {
            context = .direct(person: sender(of: direct).name)
        } else if message.thread != .main {
            context = .thread(roomName: place?.name ?? "", mark: place?.mark ?? .publicRoom)
        } else {
            context = .room(name: place?.name ?? "", mark: place?.mark ?? .publicRoom)
        }
        let threadRoot: EventId? = if case .thread(let root) = message.thread { root } else { nil }
        let record = SearchPageRecord(
            event: message.event, room: message.room, sender: message.sender, threadRoot: threadRoot, kinds: message.kinds, text: message.text, sent: message.sent)
        let replies = message.replies.map { SearchReplies(count: $0.count, last: $0.last, repliers: $0.repliers.map(sender(of:))) }
        return SearchMessageResult(
            record: record, score: match.score, matches: match.spans, senderName: sender(of: message.sender).name, context: context, edited: message.edited,
            files: message.files, replies: replies, found: message.found,
            standing: MessageHitStanding(conversation: place?.left == true ? .left : .joined, event: .held), senderPhoto: sender(of: message.sender).photo)
    }
}

/// A person of the corpus.
nonisolated package struct SearchStandInPerson: Sendable, Hashable {
    /// Their user ID.
    package let user: UserId
    /// Their display name.
    package let name: String
    /// Whether a direct conversation with them exists.
    package let direct: Bool
    /// Whether the From popover lists them as recent.
    package let recent: Bool
    /// Their photo, which their results show; nil for none.
    package let photo: MxcUri?

    /// A person of these parts.
    package init(user: UserId, name: String, direct: Bool = false, recent: Bool = false, photo: MxcUri? = nil) {
        self.user = user
        self.name = name
        self.direct = direct
        self.recent = recent
        self.photo = photo
    }
}

/// A conversation of the corpus. Whose conversation it is comes as the one rule's answer (`ConversationFace`, what
/// `ConversationFaces.face` reads from a store), so the stand-in draws a conversation as the sidebar would.
nonisolated package struct SearchStandInRoom: Sendable, Hashable {
    /// The room.
    package let room: RoomId
    /// Its name.
    package let name: String
    /// Its alias's local part, empty when it has none.
    package let alias: String
    /// Who it is drawn as, by the one rule.
    package let face: ConversationFace
    /// Whether anyone may join it (a room's mark: `number` or `lock`).
    package let anyoneMayJoin: Bool
    /// Its joined members.
    package let members: Int
    /// Whether it is encrypted.
    package let encrypted: Bool
    /// Whether the In popover lists it as recent.
    package let recent: Bool
    /// Whether the person has left it: its hits stay findable and say so.
    package let left: Bool

    /// A conversation of these parts.
    package init(
        room: RoomId, name: String, alias: String, face: ConversationFace, anyoneMayJoin: Bool, members: Int, encrypted: Bool, recent: Bool = false,
        left: Bool = false
    ) {
        self.room = room
        self.name = name
        self.alias = alias
        self.face = face
        self.anyoneMayJoin = anyoneMayJoin
        self.members = members
        self.encrypted = encrypted
        self.recent = recent
        self.left = left
    }

    /// The mark search draws, from the face.
    package var mark: SearchRoomMark {
        SearchRoomMark(face: face, space: false, anyoneMayJoin: anyoneMayJoin)
    }

    /// The person of a person's conversation (for `with:` and the context line), from the face.
    package var direct: UserId? {
        face.person
    }

    /// What an `in:` clause writes for it (Q11): `#alias:server`, or the quoted name.
    package var clause: String {
        alias.isEmpty ? name : "#\(alias):\(room.rawValue.split(separator: ":").last.map(String.init) ?? "")"
    }

    /// Its name as the row shows it: "#product" for a room anyone may join, the name alone otherwise.
    package var shownName: String {
        mark == .publicRoom ? "#\(name)" : name
    }

    /// The conversation as search lists it.
    package var conversation: SearchConversation {
        SearchConversation(
            room: room, name: name, mark: mark, line: encrypted ? .members(members) : .notEncrypted(members: members), membership: .joined,
            encrypted: encrypted)
    }
}

/// A message of the corpus.
nonisolated package struct SearchStandInMessage: Sendable, Hashable {
    /// Its event.
    package let event: EventId
    /// Its room.
    package let room: RoomId
    /// Its sender.
    package let sender: UserId
    /// When it was sent.
    package let sent: Date
    /// Its text.
    package let text: String
    /// Its timeline.
    package let thread: ThreadSelection
    /// Its files.
    package let files: [SearchAttachment]
    /// Its thread's replies, for a root with replies.
    package let replies: SearchStandInReplies?
    /// The people it mentions.
    package let mentions: [UserId]
    /// Whether it is pinned.
    package let pinned: Bool
    /// Whether it has a reaction.
    package let reacted: Bool
    /// Whether it was edited.
    package let edited: Bool
    /// Where it was found.
    package let found: SearchFoundWhere
    /// Whether its conversation is a direct one.
    package let direct: Bool

    /// A message of these parts.
    package init(
        event: EventId, room: RoomId, sender: UserId, sent: Date, text: String, thread: ThreadSelection = .main, files: [SearchAttachment] = [],
        replies: SearchStandInReplies? = nil, mentions: [UserId] = [], pinned: Bool = false, reacted: Bool = false, edited: Bool = false,
        found: SearchFoundWhere = .thisMac, direct: Bool = false
    ) {
        self.event = event
        self.room = room
        self.sender = sender
        self.sent = sent
        self.text = text
        self.thread = thread
        self.files = files
        self.replies = replies
        self.mentions = mentions
        self.pinned = pinned
        self.reacted = reacted
        self.edited = edited
        self.found = found
        self.direct = direct
    }

    /// What it is, for `has:` and `is:`.
    package var kinds: SearchMessageKinds {
        let facts: [(SearchMessageKind, Bool)] = [
            (.link, text.contains("https://") || text.contains("http://")), (.file, !files.isEmpty), (.image, files.contains { $0.kind == .visual }),
            (.reaction, reacted), (.pin, pinned), (.thread, thread != .main || replies != nil), (.direct, direct),
        ]
        return SearchMessageKinds(facts.filter(\.1).map(\.0))
    }
}

/// A thread root's replies.
nonisolated package struct SearchStandInReplies: Sendable, Hashable {
    /// How many.
    package let count: Int
    /// When the last was sent.
    package let last: Date
    /// The last repliers, newest first.
    package let repliers: [UserId]

    /// Replies of these parts.
    package init(count: Int, last: Date, repliers: [UserId]) {
        self.count = count
        self.last = last
        self.repliers = repliers
    }
}
