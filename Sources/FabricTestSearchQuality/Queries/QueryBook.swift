/// The questions and the messages written to answer them (and to trap a poor engine), before the generator places them
/// in the company's conversations. Everything here is fixed: the same at every seed and every size. A question owns
/// its words: no other message of the corpus holds them as words (`CorpusTests` checks it), so a message the question
/// does not grade is truly irrelevant to it.
///
/// How grades are chosen (the provisional bar, rules 1 and 3; when the spec differs, these follow the spec):
/// - the answer holds every word, whole, close together and in the typed order, in a conversation the viewer uses;
/// - "about" holds every word, whole, but older, scattered, in another order, or in a conversation used less;
/// - "mentions" holds every word only in passing (far apart in a long message) or only as another form;
/// - a word only at the beginning of a longer word is worth nothing but is allowed; a word only inside a longer
///   word, a message outside a filter or without the phrase, and deleted or edited-away words are never returned.
enum QueryBook {
    /// Every question's draft, in report order.
    static func drafts() -> [QueryDraft] {
        WordQuestions.all() + FilterQuestions.all() + OtherQuestions.all() + OrderQuestions.all() + FilterQuestions.kindFilters()
            + SpeedQuestions.all() + TypoQuestions.all() + MentionQuestions.all() + BooleanQuestions.all() + TimeZoneQuestions.all() + CoverageQuestions.all()
            + MoreScriptQuestions.all()
    }

    /// Conversations the viewer opens most.
    static let frequent = ["general", "engineering", "eng-backend", "deploys", "infra", "standup", "product"]
    /// Conversations the viewer opens now and then.
    static let medium = ["design", "support", "sales", "data", "platform", "docs", "qa", "release", "api", "growth", "marketing"]
    /// Conversations the viewer almost never opens.
    static let rare = ["legal", "partnerships", "old-website", "comp-review", "@ipetrov", "board-prep", "@cvidal", "facilities"]
    /// People who write the planted messages, none of them a name any question searches for.
    static let writers = ["praman", "tortega", "gokafor", "lweber", "cmartin", "ytanaka", "hnovak", "dramos", "fzahra", "mchen", "nfischer"]

    /// `list[index % count]`.
    static func cycle(_ list: [String], _ index: Int) -> String {
        list[index % list.count]
    }
}

/// One question before placement.
struct QueryDraft: Sendable {
    /// What it exercises.
    let queryClass: QueryClass
    /// The words searched for, as typed; a phrase is quoted here.
    let search: String
    /// The modifiers.
    let filter: FilterDraft
    /// The searched words, unquoted.
    let words: [String]
    /// The phrases.
    let phrases: [[String]]
    /// The excluded words.
    let excluded: [String]
    /// The planted messages.
    let messages: [PlantedMessage]
    /// The words only this question's messages hold.
    let anchorWords: [String]
    /// Ordered pairs by message position: the first comes before the second, by the statement named.
    let pairs: [(first: Int, second: Int, statement: String)]

    /// A draft of these parts.
    init(
        _ queryClass: QueryClass, _ search: String, filter: FilterDraft = FilterDraft(), words: [String]? = nil, phrases: [[String]] = [],
        excluded: [String] = [], pairs: [(first: Int, second: Int, statement: String)] = [], anchors: [String]? = nil,
        _ messages: [PlantedMessage]
    ) {
        self.pairs = pairs
        self.queryClass = queryClass
        self.search = search
        self.filter = filter
        self.words = words ?? search.split(separator: " ").map(String.init)
        self.phrases = phrases
        self.excluded = excluded
        self.messages = messages
        anchorWords = (anchors ?? self.words).flatMap(ReferenceText.foldedWords)
    }
}

/// A modifier set by handles, conversation names and day ages, before placement.
struct FilterDraft: Sendable {
    /// `from:@handle`.
    var from: String?
    /// `in:#name` or `in:@handle`.
    var conversation: String?
    /// `with:@handle`.
    var with: String?
    /// `before:` the day this many days before the corpus ends.
    var before: Int?
    /// `after:` that day.
    var after: Int?
    /// `on:` that day.
    var on: Int?
    /// `during:` the month of that day.
    var duringMonth: Int?
    /// `during:` the year of that day.
    var duringYear: Int?
    /// `has:link`.
    var hasLink = false
    /// `has:file`.
    var hasFile = false
    /// `is:thread`.
    var isThread = false
    /// `has:image`.
    var hasImage = false
    /// `has:reaction`.
    var hasReaction = false
    /// `has:pin`.
    var hasPin = false
    /// `is:dm`.
    var isDirect = false
    /// `mentions:@handle`.
    var mentions: String?
    /// `mentions:me`.
    var mentionsMe = false
}

/// Where a planted message sits in a thread.
enum PlantedThread: Sendable, Equatable {
    /// Not in a thread, or the root of one.
    case none
    /// A reply to the planted message at this position of the same question.
    case reply(Int)
}

/// One planted message, by names; the generator resolves them.
struct PlantedMessage: Sendable {
    /// `general`, `@handle` (a direct conversation with the viewer) or a private group's name.
    let conversation: String
    /// The sender's handle.
    let sender: String
    /// Days before the corpus ends.
    let age: Int
    /// Minute of that day (UTC).
    let minute: Int
    /// The text.
    let text: String
    /// Its grade for the question; nil to let the generator grade it by the question's filter.
    let grade: Grade?
    /// Thread position.
    let thread: PlantedThread
    /// Attached file names.
    let files: [String]
    /// Emoji the viewer reacted with.
    let reactions: [String]
    /// Handles of the people it pills.
    let mentions: [String]
    /// Whether it mentions `@room`.
    let mentionsEveryone: Bool
    /// Whether this Mac holds it.
    let availability: Availability
    /// Whether it is pinned.
    let pinned: Bool
    /// Edits and deletion.
    let history: MessageHistory

    /// A message of these parts.
    init(
        _ conversation: String, _ sender: String, age: Int, minute: Int = 600, _ text: String, _ grade: Grade?, thread: PlantedThread = .none,
        files: [String] = [], reactions: [String] = [], pinned: Bool = false, mentions: [String] = [], mentionsEveryone: Bool = false,
        history: MessageHistory = .original, availability: Availability = .onThisMac
    ) {
        self.availability = availability
        self.mentions = mentions
        self.mentionsEveryone = mentionsEveryone
        self.reactions = reactions
        self.pinned = pinned
        self.conversation = conversation
        self.sender = sender
        self.age = age
        self.minute = minute
        self.text = text
        self.grade = grade
        self.thread = thread
        self.files = files
        self.history = history
    }
}
