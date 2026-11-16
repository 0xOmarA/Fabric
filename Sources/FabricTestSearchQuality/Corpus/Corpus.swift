/// A generated company's chat as one person sees it (the viewer): people, conversations, messages over two years, and
/// the graded questions whose answers were written into it. Nothing in it comes from real data: every name and every
/// message is made by `CorpusGenerator` from a seed.
///
/// The planted messages (the answers to the questions and the traps around them) are the same at every size; the
/// filler around them grows with the size. A message id is the same at every size, so a question's truth holds at
/// 10,000, 100,000 and 1,000,000 messages alike.
package struct Corpus: Sendable {
    /// The seed the filler was drawn from.
    package let seed: UInt64
    /// Everyone in the company, the viewer first.
    package let people: [Person]
    /// Every conversation the viewer can read.
    package let conversations: [Conversation]
    /// Every message, oldest first; ties keep the order they were written in.
    package let messages: [Message]
    /// The questions with their truth.
    package let queries: [GradedQuery]
    /// The end of the last day of the corpus: "now" for recency (R6, R10) and for `today` in dates. Dates are read in
    /// UTC, the corpus's time zone (Q12 says this Mac's zone; an engine under test is run with UTC).
    package let now: Int64
    /// The position of each message in `messages`.
    private let positions: [MessageID: Int]

    /// The person who searches.
    package var viewer: Person { people[0] }

    /// A corpus of these parts; `messages` must be sorted oldest first.
    package init(seed: UInt64, people: [Person], conversations: [Conversation], messages: [Message], queries: [GradedQuery], now: Int64) {
        self.seed = seed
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
    package func message(_ id: MessageID) -> Message? {
        positions[id].map { messages[$0] }
    }

    /// The person `id`.
    package func person(_ id: PersonID) -> Person {
        people[id.index]
    }

    /// The conversation `id`.
    package func conversation(_ id: ConversationID) -> Conversation {
        conversations[id.index]
    }
}

/// A person, by position in `Corpus.people`.
package struct PersonID: Sendable, Hashable, Comparable {
    /// The position.
    package let index: Int

    /// The person at `index`.
    package init(_ index: Int) {
        self.index = index
    }

    /// By position.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.index < rhs.index }
}

/// A conversation, by position in `Corpus.conversations`.
package struct ConversationID: Sendable, Hashable, Comparable {
    /// The position.
    package let index: Int

    /// The conversation at `index`.
    package init(_ index: Int) {
        self.index = index
    }

    /// By position.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.index < rhs.index }
}

/// A message's stable name: `p<query>-<n>` for a planted message, `f<n>` for filler. The same at every corpus size.
package struct MessageID: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The name.
    package let raw: String

    /// The message named `raw`.
    package init(_ raw: String) {
        self.raw = raw
    }

    /// The name.
    package var description: String { raw }

    /// By name.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.raw < rhs.raw }
}

/// One person of the company.
package struct Person: Sendable, Hashable {
    /// Their position.
    package let id: PersonID
    /// The name shown on their messages, such as "Daniel Kim"; two people may share one.
    package let displayName: String
    /// Their unique handle, written `@handle` in a query's `from:` and `with:`.
    package let handle: String
}

/// What kind of conversation it is.
package enum ConversationKind: Sendable, Hashable {
    /// A public channel, `#name`.
    case channel
    /// A private channel, `#name`, only for its members.
    case privateGroup
    /// A direct conversation between the viewer and one or more others.
    case direct
}

/// A conversation the viewer can read.
package struct Conversation: Sendable, Hashable {
    /// Its position.
    package let id: ConversationID
    /// Channel, private group or direct.
    package let kind: ConversationKind
    /// A channel's name without `#`; a direct conversation's name is its other members' handles joined by commas.
    package let name: String
    /// Its members, the viewer among them.
    package let members: [PersonID]
    /// On how many of the last 14 days the viewer opened it (R7: a conversation opened on at least 3 of them, or where
    /// the viewer wrote in the last 30 days, is one they use).
    package let openDays: Int
}

/// What happened to a message after it was sent.
package enum MessageHistory: Sendable, Hashable {
    /// Never changed.
    case original
    /// Edited: `previous` is what it said before; only `Message.text` is current.
    case edited(previous: String)
    /// Deleted: `previous` is what it said; its `text` is empty and nothing may find it.
    case deleted(previous: String)
}

/// One message.
package struct Message: Sendable, Hashable {
    /// Its stable name.
    package let id: MessageID
    /// Where it was sent.
    package let conversation: ConversationID
    /// Who sent it.
    package let sender: PersonID
    /// When, in milliseconds since 1970 (UTC).
    package let time: Int64
    /// What it says now (empty once deleted).
    package let text: String
    /// The thread's first message when this is a reply in a thread.
    package let threadRoot: MessageID?
    /// The names of the files it carries.
    package let files: [String]
    /// The people it mentions with `@`.
    package let mentions: [PersonID]
    /// Edits and deletion.
    package let history: MessageHistory

    /// A message of these parts.
    package init(
        id: MessageID, conversation: ConversationID, sender: PersonID, time: Int64, text: String, threadRoot: MessageID? = nil,
        files: [String] = [], mentions: [PersonID] = [], history: MessageHistory = .original
    ) {
        self.id = id
        self.conversation = conversation
        self.sender = sender
        self.time = time
        self.text = text
        self.threadRoot = threadRoot
        self.files = files
        self.mentions = mentions
        self.history = history
    }

    /// Whether it carries a link.
    package var hasLink: Bool { text.contains("https://") || text.contains("http://") }
}
