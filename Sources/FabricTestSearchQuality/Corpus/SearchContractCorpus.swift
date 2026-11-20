/// Search cases with expected event IDs written independently of the reader and the index.
package enum SearchContractCorpus {
    /// Search time, after every event, in milliseconds UTC.
    package static let now: Int64 = 1_736_006_400_000
    /// The room selected by the room filter.
    private static let planning = ConversationID(0)
    /// The room that contributes the otherwise identical budget distractor.
    private static let elsewhere = ConversationID(1)
    /// The signed-in user that Mentions Me resolves.
    private static let viewer = PersonID(0)
    /// The sender selected by the sender filter.
    private static let ann = PersonID(1)
    /// A sender and mention target distinct from the selected ones.
    private static let ben = PersonID(2)

    /// A first-page assertion. For the deep answer, only the first hit has a required position.
    package struct Question: Sendable {
        /// Text as the person would type it.
        package let query: String
        /// Expected event IDs in the required order.
        package let first: [MessageID]
        /// Whether the expected IDs exhaust the first page.
        package let exact: Bool
        /// Sort chosen for this search.
        package let order: YardstickOrder

        /// A query with literal expected event IDs.
        init(_ query: String, _ first: [String], exact: Bool = true, order: YardstickOrder = .relevant) {
            self.query = query
            self.first = first.map(MessageID.init)
            self.exact = exact
            self.order = order
        }
    }

    /// The questions and their first-page contract.
    package static let questions: [Question] = [
        Question("search", ["whole-search"]),
        Question("harbor schedule", ["adjacent", "scattered"]),
        Question("launch checklist", ["buried"], exact: false),
        Question("budget in:#planning", ["budget-author", "budget-other-author", "budget-older"], order: .newest),
        Question("budget from:@ann", ["budget-author", "budget-other-room", "budget-older"], order: .newest),
        Question("budget on:2025-01-04", ["budget-author", "budget-other-author", "budget-other-room"], order: .newest),
        Question("budget in:#planning from:@ann on:2025-01-04", ["budget-author"], order: .newest),
        Question("checkin mentions:me", ["mention-viewer"]),
        Question("cafe", ["accented"]),
        Question("ZEPHYR", ["lowercase"]),
        Question("a", ["letter"]),
        Question("7", ["digit"]),
        Question("no-such-ticket", []),
    ]

    /// The fixed account events, in origin-time order.
    package static func make() -> Corpus {
        let people = [
            Person(id: viewer, displayName: "Robin Reed", handle: "robin"),
            Person(id: ann, displayName: "Ann Rao", handle: "ann"),
            Person(id: ben, displayName: "Ben Lee", handle: "ben"),
        ]
        let conversations = [
            Conversation(id: planning, kind: .channel, name: "planning", members: [viewer, ann, ben], isEncrypted: false, openDays: 0),
            Conversation(id: elsewhere, kind: .channel, name: "elsewhere", members: [viewer, ann, ben], isEncrypted: false, openDays: 0),
        ]
        let referenceDay: Int64 = 1_735_948_800_000 // 2025-01-04 at midnight UTC.
        let messages = [
            message("buried", "launch checklist ready", at: referenceDay - 172_800_000),
            message("budget-older", "budget approved", at: referenceDay - 1),
            message("budget-other-room", "budget approved", in: elsewhere, at: referenceDay + 1),
            message("budget-other-author", "budget approved", by: ben, at: referenceDay + 2),
            message("budget-author", "budget approved", at: referenceDay + 3),
            message("adjacent", "harbor schedule approved", at: referenceDay + 4),
            message("scattered", "harbor changes are in the current operations schedule", at: referenceDay + 5),
            message("whole-search", "search works", at: referenceDay + 6),
            message("inside-word", "research complete", at: referenceDay + 7),
            message("word-beginning", "searchlight fitted", at: referenceDay + 8),
            message("mention-viewer", "checkin for Robin", at: referenceDay + 9, mentions: [viewer]),
            message("mention-other", "checkin for Robin", at: referenceDay + 10, mentions: [ben]),
            message("name-only", "checkin for Robin", at: referenceDay + 11),
            message("own-mention", "checkin for Robin", by: viewer, at: referenceDay + 12, mentions: [viewer]),
            message("accented", "Café reopening", at: referenceDay + 13),
            message("lowercase", "zephyr arrived", at: referenceDay + 14),
            message("letter", "a", at: referenceDay + 15),
            message("short-distractors", "an area 17", at: referenceDay + 16),
            message("digit", "7", at: referenceDay + 17),
        ]
        let newer = (0..<130).map { index in
            message(
                "later-\(index)", "launch changes in the afternoon without the original operations checklist",
                at: referenceDay + 100 + Int64(index))
        }
        return Corpus(seed: 0, people: people, conversations: conversations, messages: messages + newer, queries: [], now: now, clock: ViewerClock(timeZone: "UTC"))
    }

    /// A held message with an event ID distinct from every other fixture event.
    private static func message(
        _ id: String, _ text: String, in room: ConversationID = planning, by sender: PersonID = ann, at time: Int64,
        mentions: [PersonID] = []
    ) -> Message {
        Message(id: MessageID(id), conversation: room, sender: sender, time: time, text: text, mentions: mentions)
    }
}
