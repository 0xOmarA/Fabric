/// A generated company's chat as one person sees it (the viewer): people, conversations, messages over two years, and
/// the graded questions whose answers were written into it. Nothing in it comes from real data: every name and every
/// message is made by `CorpusGenerator` from a seed.
///
/// The planted messages (the answers to the questions and the traps around them) are the same at every size; the
/// filler around them grows with the size. A message id is the same at every size, so a question's truth holds at
/// 10,000, 100,000 and 1,000,000 messages alike.
struct Corpus: Sendable {
    /// The seed the filler was drawn from.
    let seed: UInt64
    /// Everyone in the company, the viewer first.
    let people: [Person]
    /// Every conversation the viewer can read.
    let conversations: [Conversation]
    /// Every message, oldest first; ties keep the order they were written in.
    let messages: [Message]
    /// The questions with their truth.
    let queries: [GradedQuery]
    /// The end of the last local day of the corpus: "now" for recency (R6, R10) and for `today` in dates.
    let now: Int64
    /// The viewer's time zone: every date of a query is a local day of it (Q12).
    let clock: ViewerClock
    /// The position of each message in `messages`.
    private let positions: [MessageID: Int]

    /// The person who searches.
    var viewer: Person { people[0] }

    /// A corpus of these parts; `messages` must be sorted oldest first.
    init(
        seed: UInt64, people: [Person], conversations: [Conversation], messages: [Message], queries: [GradedQuery], now: Int64,
        clock: ViewerClock
    ) {
        self.seed = seed
        self.clock = clock
        self.now = now
        self.people = people
        self.conversations = conversations
        self.messages = messages
        self.queries = queries
        var positions: [MessageID: Int] = [:]
        positions.reserveCapacity(messages.count)
        for (index, message) in messages.enumerated() {
            positions[message.id] = index
        }
        self.positions = positions
    }

    /// The message `id`, or nil when the corpus holds none.
    func message(_ id: MessageID) -> Message? {
        positions[id].map { messages[$0] }
    }

    /// The person `id`.
    func person(_ id: PersonID) -> Person {
        people[id.index]
    }

    /// The conversation `id`.
    func conversation(_ id: ConversationID) -> Conversation {
        conversations[id.index]
    }

    /// Whether `message` is in a direct conversation (the spec's `is:dm`).
    func isDirect(_ message: Message) -> Bool {
        conversation(message.conversation).kind == .direct
    }
}

/// A person, by position in `Corpus.people`.
struct PersonID: Sendable, Hashable, Comparable {
    /// The position.
    let index: Int

    /// The person at `index`.
    init(_ index: Int) {
        self.index = index
    }

    /// By position.
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.index < rhs.index }
}

/// A conversation, by position in `Corpus.conversations`.
struct ConversationID: Sendable, Hashable, Comparable {
    /// The position.
    let index: Int

    /// The conversation at `index`.
    init(_ index: Int) {
        self.index = index
    }

    /// By position.
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.index < rhs.index }
}

/// A message's stable name: `p<query>-<n>` for a planted message, `f<n>` for filler. The same at every corpus size.
struct MessageID: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The name.
    let raw: String

    /// The message named `raw`.
    init(_ raw: String) {
        self.raw = raw
    }

    /// The name.
    var description: String { raw }

    /// By name.
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.raw < rhs.raw }
}

/// One person of the company.
struct Person: Sendable, Hashable {
    /// Their position.
    let id: PersonID
    /// The name shown on their messages, such as "Daniel Kim"; two people may share one.
    let displayName: String
    /// Their unique handle, written `@handle` in a query's `from:` and `with:`.
    let handle: String

    /// Their user ID, `@handle:fabric.example` (M5: a mention pill is found by it and by its local part).
    var userID: String { "@\(handle):fabric.example" }
}

/// What kind of conversation it is.
enum ConversationKind: Sendable, Hashable {
    /// A public channel, `#name`.
    case channel
    /// A private channel, `#name`, only for its members.
    case privateGroup
    /// A direct conversation between the viewer and one or more others.
    case direct
}

/// A conversation the viewer can read.
struct Conversation: Sendable, Hashable {
    /// Its position.
    let id: ConversationID
    /// Channel, private group or direct.
    let kind: ConversationKind
    /// A channel's name without `#`; a direct conversation's name is its other members' handles joined by commas.
    let name: String
    /// Its members, the viewer among them.
    let members: [PersonID]
    /// Whether it is end-to-end encrypted (private groups and direct conversations): its history is on this Mac only as
    /// far as this Mac downloaded and decrypted it (C7).
    let isEncrypted: Bool
    /// On how many of the last 14 days the viewer opened it (R7: a conversation opened on at least 3 of them, or where
    /// the viewer wrote in the last 30 days, is one they use).
    let openDays: Int
}

/// What happened to a message after it was sent.
enum MessageHistory: Sendable, Hashable {
    /// Never changed.
    case original
    /// Edited: `previous` is what it said before; only `Message.text` is current.
    case edited(previous: String)
    /// Deleted: `previous` is what it said; its `text` is empty and nothing may find it.
    case deleted(previous: String)
}

/// One message, with every fact a filter runs on as data (not only as words of its text): sender, conversation (whose
/// `kind` says whether it is direct), time, thread, attachments and their kinds, links, mentions, reactions, pin.
struct Message: Sendable, Hashable {
    /// Its stable name.
    let id: MessageID
    /// Where it was sent.
    let conversation: ConversationID
    /// Who sent it.
    let sender: PersonID
    /// When, in milliseconds since 1970 (UTC).
    let time: Int64
    /// What it says now (empty once deleted).
    let text: String
    /// The thread's first message when this is a reply in a thread.
    let threadRoot: MessageID?
    /// How many replies its thread has, when it is a thread's first message (0 otherwise).
    let replyCount: Int
    /// The files it carries.
    let attachments: [Attachment]
    /// The links in its text, as written (`https://...`).
    let links: [String]
    /// The people it mentions with `@`.
    let mentions: [PersonID]
    /// Whether it mentions everyone in the conversation (`@room`).
    let mentionsEveryone: Bool
    /// Its reactions.
    let reactions: [Reaction]
    /// Whether it is pinned in its conversation now.
    let isPinned: Bool
    /// Edits and deletion.
    let history: MessageHistory
    /// Whether this Mac holds it readable: an engine indexes only messages `.onThisMac` (C1).
    let availability: Availability

    /// A message of these parts; its links are read from `text`.
    init(
        id: MessageID, conversation: ConversationID, sender: PersonID, time: Int64, text: String, threadRoot: MessageID? = nil,
        replyCount: Int = 0, attachments: [Attachment] = [], mentions: [PersonID] = [], mentionsEveryone: Bool = false, reactions: [Reaction] = [],
        isPinned: Bool = false, history: MessageHistory = .original, availability: Availability = .onThisMac
    ) {
        self.availability = availability
        self.mentionsEveryone = mentionsEveryone
        self.id = id
        self.conversation = conversation
        self.sender = sender
        self.time = time
        self.text = text
        self.threadRoot = threadRoot
        self.replyCount = replyCount
        self.attachments = attachments
        links = text.split(whereSeparator: \.isWhitespace).filter { $0.hasPrefix("https://") || $0.hasPrefix("http://") }.map(String.init)
        self.mentions = mentions
        self.reactions = reactions
        self.isPinned = isPinned
        self.history = history
    }

    /// This message with `replyCount` replies.
    func withReplies(_ replyCount: Int) -> Message {
        Message(
            id: id, conversation: conversation, sender: sender, time: time, text: text, threadRoot: threadRoot, replyCount: replyCount,
            attachments: attachments, mentions: mentions, mentionsEveryone: mentionsEveryone, reactions: reactions, isPinned: isPinned,
            history: history, availability: availability)
    }

    /// This message with `availability`.
    func with(_ availability: Availability) -> Message {
        Message(
            id: id, conversation: conversation, sender: sender, time: time, text: text, threadRoot: threadRoot, replyCount: replyCount,
            attachments: attachments, mentions: mentions, mentionsEveryone: mentionsEveryone, reactions: reactions, isPinned: isPinned,
            history: history, availability: availability)
    }

    /// Whether it carries a link.
    var hasLink: Bool { !links.isEmpty }
    /// Whether it is in a thread: a reply, or a first message with replies (the spec's `is:thread`).
    var isInThread: Bool { threadRoot != nil || replyCount > 0 }
}

/// Whether this Mac holds a message readable (spec rule 4).
enum Availability: Sendable, Hashable {
    /// Stored and readable: searchable.
    case onThisMac
    /// Older history of its conversation that this Mac has not downloaded.
    case notDownloaded
    /// Stored, encrypted, its key not here yet.
    case waitingForKeys
    /// Stored, encrypted, its key withheld or lost: never readable.
    case neverReadable
}

/// A file a message carries.
struct Attachment: Sendable, Hashable {
    /// Its name.
    let name: String
    /// What it is.
    let kind: AttachmentKind

    /// The file `name`, its kind read from its extension.
    init(name: String) {
        self.name = name
        let ext = name.split(separator: ".").last.map { $0.lowercased() } ?? ""
        kind =
            switch ext {
            case "png", "jpg", "jpeg", "gif", "heic": .image
            case "mp4", "mov": .video
            case "m4a", "mp3", "wav": .audio
            default: .document
            }
    }
}

/// The kinds of attachment the spec's `has:` and `type:` tell apart.
enum AttachmentKind: Sendable, Hashable {
    /// A picture.
    case image
    /// A video.
    case video
    /// A recording.
    case audio
    /// Any other file.
    case document
}

/// One reaction: an emoji and who reacted with it.
struct Reaction: Sendable, Hashable {
    /// The emoji.
    let emoji: String
    /// Who reacted.
    let people: [PersonID]
}
