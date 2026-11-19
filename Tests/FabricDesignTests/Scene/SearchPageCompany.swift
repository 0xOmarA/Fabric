import FabricCore
import FabricPresentation
import FabricSync
import FabricTestSearchQuality
import Foundation

/// The yardstick's generated company (`CorpusGenerator`, part E) as the stand-in source's corpus: its people, its
/// channels, private groups and direct conversations, and its messages with their threads, files, links and mentions,
/// on example.org. The person searching is the corpus's viewer. Nothing in it is anyone's real chat.
enum SearchPageCompany {
    /// The small corpus, made once per process (2 to 3 s).
    static let small: Result<Corpus, CorpusFailure> = Result { () throws(CorpusFailure) in try CorpusGenerator.make(size: .small) }

    /// The small corpus.
    static func corpus() throws -> Corpus {
        try small.get()
    }

    /// When the corpus ends: "now" for its cards and "Last 7 Days".
    static func now(of corpus: Corpus) -> Date {
        Date(timeIntervalSince1970: Double(corpus.now) / 1_000)
    }

    /// A calendar in the corpus's time zone, UTC.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    /// The user ID of `person`.
    static func user(_ person: Person) throws -> UserId {
        try UserId("@\(person.handle):example.org")
    }

    /// The room ID of `conversation`.
    static func room(_ conversation: ConversationID) throws -> RoomId {
        try RoomId("!c\(conversation.index):example.org")
    }

    /// The event ID of `message`.
    static func event(_ message: MessageID) throws -> EventId {
        try EventId("$\(message.raw)")
    }

    /// `corpus` as the stand-in's corpus.
    static func standIn(_ corpus: Corpus) throws -> SearchStandInCorpus {
        let viewer = corpus.viewer
        // The people the viewer hears from most are the popovers' recent ones.
        var heard: [PersonID: Int] = [:]
        for message in corpus.messages where corpus.conversation(message.conversation).members.contains(viewer.id) && message.sender != viewer.id {
            heard[message.sender, default: 0] += 1
        }
        let recentPeople = Set(heard.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(3).map(\.key))
        let directWith = Set(
            corpus.conversations.filter { $0.kind == .direct && $0.members.contains(viewer.id) }.flatMap(\.members).filter { $0 != viewer.id })
        let people = try corpus.people.map { person in
            SearchStandInPerson(user: try user(person), name: person.displayName, direct: directWith.contains(person.id), recent: recentPeople.contains(person.id))
        }
        var spoken: [ConversationID: Int] = [:]
        for message in corpus.messages where message.sender == viewer.id {
            spoken[message.conversation, default: 0] += 1
        }
        let recentRooms = Set(spoken.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(3).map(\.key))
        let rooms = try corpus.conversations.map { conversation -> SearchStandInRoom in
            let id = try room(conversation.id)
            switch conversation.kind {
            case .channel:
                return SearchStandInRoom(
                    room: id, name: conversation.name, alias: conversation.name, face: .room, anyoneMayJoin: true, members: conversation.members.count, encrypted: false,
                    recent: recentRooms.contains(conversation.id))
            case .privateGroup:
                return SearchStandInRoom(
                    room: id, name: conversation.name, alias: "", face: .room, anyoneMayJoin: false, members: conversation.members.count, encrypted: true,
                    recent: recentRooms.contains(conversation.id))
            case .direct:
                let other = conversation.members.first { $0 != viewer.id }.map(corpus.person) ?? viewer
                let otherUser = try user(other)
                return SearchStandInRoom(
                    room: id, name: other.displayName, alias: "", face: .person(otherUser), anyoneMayJoin: false, members: conversation.members.count, encrypted: true,
                    recent: recentRooms.contains(conversation.id))
            }
        }
        var replies: [MessageID: [Message]] = [:]
        for message in corpus.messages {
            if let root = message.threadRoot {
                replies[root, default: []].append(message)
            }
        }
        let messages = try corpus.messages.compactMap { message -> SearchStandInMessage? in
            if case .deleted = message.history {
                return nil
            }
            let thread: ThreadSelection = try message.threadRoot.map { .thread(root: try event($0)) } ?? .main
            let threadReplies = try replies[message.id].map { list -> SearchStandInReplies in
                var repliers: [UserId] = []
                for reply in list.reversed() where repliers.count < 4 {
                    let replier = try user(corpus.person(reply.sender))
                    if !repliers.contains(replier) {
                        repliers.append(replier)
                    }
                }
                return SearchStandInReplies(count: list.count, last: Date(timeIntervalSince1970: Double(list.last?.time ?? message.time) / 1_000), repliers: repliers)
            }
            let edited: Bool = if case .edited = message.history { true } else { false }
            return SearchStandInMessage(
                event: try event(message.id), room: try room(message.conversation), sender: try user(corpus.person(message.sender)),
                sent: Date(timeIntervalSince1970: Double(message.time) / 1_000), text: message.text, thread: thread,
                files: message.attachments.map { SearchAttachment(name: $0.name, kind: $0.kind == .image || $0.kind == .video ? .visual : .document) },
                replies: threadReplies, mentions: try message.mentions.map { try user(corpus.person($0)) }, pinned: message.isPinned,
                reacted: !message.reactions.isEmpty, edited: edited,
                direct: corpus.conversation(message.conversation).kind == .direct)
        }
        return SearchStandInCorpus(me: try user(viewer), people: people, rooms: rooms, messages: messages, calendar: calendar)
    }
}
