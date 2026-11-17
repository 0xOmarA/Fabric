/// One question with its truth: what the viewer types, and the grade of every message written for it. A message the
/// question does not grade is irrelevant to it (gain 0). Grades are known by construction: `QueryBook` writes each
/// planted message for a grade; nobody judges them afterwards.
package struct GradedQuery: Sendable {
    /// `q001`, stable across sizes and runs.
    package let id: String
    /// What the question exercises.
    package let queryClass: QueryClass
    /// What the viewer types.
    package let text: String
    /// The grade of each planted message.
    package let grades: [MessageID: Grade]
    /// The filter the modifiers of `text` express (empty without modifiers).
    package let filter: QueryFilter
    /// The words searched for, outside modifiers, as typed (a phrase's words included).
    package let words: [String]
    /// The exact phrases, each as its words.
    package let phrases: [[String]]
    /// The words excluded with `-word`.
    package let excluded: [String]
    /// Pairs whose order is a must-rule: the first message comes before the second.
    package let orderedPairs: [OrderedPair]
    /// The words only this question's messages hold (filler never does, `CorpusTests` checks it).
    package let anchorWords: [String]

    /// A question of these parts.
    package init(
        id: String, queryClass: QueryClass, text: String, grades: [MessageID: Grade], filter: QueryFilter = QueryFilter(),
        words: [String], phrases: [[String]] = [], excluded: [String] = [], orderedPairs: [OrderedPair] = [],
        anchorWords: [String] = []
    ) {
        self.anchorWords = anchorWords
        self.orderedPairs = orderedPairs
        self.id = id
        self.queryClass = queryClass
        self.text = text
        self.grades = grades
        self.filter = filter
        self.words = words
        self.phrases = phrases
        self.excluded = excluded
    }

    /// The messages that answer the question at all (answer, about, mentions): for a filtered question, exactly the
    /// set a correct engine returns.
    package var relevant: Set<MessageID> {
        Set(grades.filter { $0.value.gain > 0 }.map(\.key))
    }

    /// The messages that must never be returned.
    package var forbidden: Set<MessageID> {
        Set(grades.filter(\.value.isForbidden).map(\.key))
    }
}

/// How well a message answers a question.
package enum Grade: Sendable, Hashable {
    /// The message that is the answer.
    case answer
    /// A message about the subject: the words, in a weaker way (older, scattered, an inflection, a less used place).
    case about
    /// A message that merely holds the words.
    case mentions
    /// The search word only as the beginning of a longer word ("searchlight" for "search", "Sarah" for "Sara"): a
    /// different word (M9, M12: derived words are different words). Never returned unless the query asks with `*`.
    case wordBeginning
    /// The search word only inside another word ("research" for "search"): never returned under bar rule 1.
    case insideWord
    /// Holds the words but is outside what the query asks for: another person, place or date, an excluded word,
    /// the words not as the phrase. Never returned.
    case outsideQuery
    /// Deleted, or holding the words only before an edit. Never returned.
    case removed
    /// Not held by this Mac (not downloaded, waiting for keys, never readable). Never returned; the coverage note
    /// names its conversation.
    case notHeld

    /// The gain of nDCG: 3, 2, 1, else 0.
    package var gain: Int {
        switch self {
        case .answer: 3
        case .about: 2
        case .mentions: 1
        case .wordBeginning, .insideWord, .outsideQuery, .removed, .notHeld: 0
        }
    }

    /// Whether returning the message is a fault in itself.
    package var isForbidden: Bool {
        switch self {
        case .wordBeginning, .insideWord, .outsideQuery, .removed, .notHeld: true
        case .answer, .about, .mentions: false
        }
    }
}

/// What a question exercises; the scores are reported class by class.
package enum QueryClass: String, Sendable, Hashable, CaseIterable, Comparable {
    /// One word.
    case oneWord
    /// Several words, typed in the order the answer has them.
    case wordsInOrder
    /// Several words, typed in another order.
    case wordsOutOfOrder
    /// A quoted phrase.
    case exactPhrase
    /// A word whose answer holds another form of it.
    case inflection
    /// A word's beginning, as typed so far.
    case wordBeginning
    /// A person's name.
    case name
    /// A code identifier: snake_case, PR-1234, a path, a link.
    case identifier
    /// A number.
    case number
    /// A misspelt word.
    case misspelling
    /// `from:`.
    case fromFilter
    /// `in:`.
    case inFilter
    /// `with:`.
    case withFilter
    /// `before:`.
    case beforeDate
    /// `after:`.
    case afterDate
    /// `on:`.
    case onDate
    /// `during:`.
    case duringDate
    /// `has:link`.
    case hasLink
    /// `has:file`.
    case hasFile
    /// `is:thread`.
    case isThread
    /// `-word`.
    case exclusion
    /// Several modifiers together.
    case combinedFilters
    /// `has:image`, `has:reaction`, `has:pin`, `is:dm`.
    case kindFilter
    /// `mentions:@handle`.
    case mentionsFilter
    /// `mentions:me`.
    case mentionsMe
    /// `OR` and how clauses combine (Q1, Q5, Q8): `a OR b`, `OR` binding tighter than spaces, a lowercase `or` as a
    /// word, repeated `from:` and `in:` values (either), repeated `has:` (both), clause order, a repeated clause.
    case orQuery
    /// A date modifier on a local day the viewer's time zone and UTC disagree about: summer time's two changes and
    /// local midnight (Q12).
    case timeZoneDates
    /// Messages this Mac does not hold, and what the coverage note says about their conversations (C1 to C6).
    case coverage
    /// German.
    case german
    /// French.
    case french
    /// Spanish.
    case spanish
    /// Arabic.
    case arabic
    /// Chinese.
    case chinese
    /// Japanese.
    case japanese
    /// An old answer against recent messages that only hold the words.
    case oldAnswer
    /// The answer sits in a conversation the viewer rarely opens.
    case rarelyOpened
    /// One letter or digit: judged by the hard rules only (M17, M24).
    case singleLetter
    /// Two messages that differ in one signal of order only (R4 to R9, and R10's worked pairs): judged by their order.
    case orderPair
    /// The best answer is older than hundreds of weaker matches (R11): judged by whether it is on the first page.
    case deepAnswer
    /// A word in about one message in ten, every one older than a year: the first page's bound is weakest on it
    /// (search-engine-options section 4). Judged by the hard rules and the first page's work.
    case oldFrequentWord
    /// A word in more than two messages in five ("the", about 62%). Judged by the hard rules and the first page's work.
    case commonWord
    /// A common word's beginning with `*` (M15). Judged by the hard rules and the first page's work.
    case prefixStar
    /// A typing mistake T1 corrects (one edit in five to eight letters, two from nine), typed nowhere: the corrected
    /// query's messages are the answer (T4).
    case typoWithinBounds
    /// A typing mistake T1 never corrects (too short, too many edits, a number, a compound, a word with a digit, a
    /// phrase, an excluded term, a prefix, Chinese or Japanese, a modifier's value): searched as typed.
    case typoBeyondBounds
    /// A typing mistake whose only correction is a word no indexed message holds (deleted, or edited away): T2.
    case typoInventedCorrection
    /// A typing mistake found once, its correction four times: the typed results only (T5; "Did you mean" is the
    /// window's).
    case typoFoundRarely
    /// A mention pill searched by its person's user ID or its local part (M5); the same shown name pilling someone
    /// else is outside the query.
    case mentionByUserID

    /// Whether the question carries modifiers, so its result is a set that is right or wrong.
    package var isFiltered: Bool {
        switch self {
        case .fromFilter, .inFilter, .withFilter, .beforeDate, .afterDate, .onDate, .duringDate, .hasLink, .hasFile, .isThread,
            .exclusion, .combinedFilters, .kindFilter, .mentionsFilter, .mentionsMe, .orQuery, .timeZoneDates, .coverage:
            true
        default:
            false
        }
    }

    /// Whether the question is graded at all (a one-letter question is judged by the hard rules only).
    package var isGraded: Bool {
        switch self {
        case .singleLetter, .orderPair, .oldFrequentWord, .commonWord, .prefixStar, .typoBeyondBounds, .typoInventedCorrection: false
        default: true
        }
    }

    /// Whether "inside a word" means something for its words: Latin-script words outside identifiers and German
    /// compounds. Arabic attaches articles, Chinese and Japanese have no spaces, an identifier's parts are joined by
    /// punctuation, a number is also itself without group separators (M3: "18,400" is "18400"); there the word rules
    /// are not applied, and their traps are judged by their grades (`HardRule.forbiddenNeverReturned`).
    package var hasWordBoundaries: Bool {
        switch self {
        case .identifier, .number, .german, .french, .spanish, .arabic, .chinese, .japanese, .misspelling, .orderPair, .typoWithinBounds,
            .typoBeyondBounds, .typoInventedCorrection, .typoFoundRarely, .mentionByUserID:
            false
        default: !isFiltered
        }
    }

    /// The kind of search a class is about, in plain words, for the report's summary; searches of several words, word
    /// forms, phrases and filters come first.
    package var family: QueryFamily {
        switch self {
        case .wordsInOrder: .severalWordsInOrder
        case .wordsOutOfOrder: .severalWordsInAnotherOrder
        case .exactPhrase: .exactPhrases
        case .inflection: .wordForms
        case .misspelling, .typoWithinBounds, .typoBeyondBounds, .typoInventedCorrection, .typoFoundRarely: .typingMistakes
        case .fromFilter, .inFilter, .withFilter, .beforeDate, .afterDate, .onDate, .duringDate, .hasLink, .hasFile, .isThread, .exclusion,
            .combinedFilters, .kindFilter, .mentionsFilter, .mentionsMe, .timeZoneDates:
            .filters
        case .orQuery: .boolean
        case .coverage: .coverage
        case .wordBeginning, .prefixStar: .wordBeginnings
        case .oldAnswer, .rarelyOpened, .deepAnswer: .bestAnswerNotNewest
        case .name, .identifier, .number, .mentionByUserID: .namesCodesNumbers
        case .german, .french, .spanish, .arabic, .chinese, .japanese: .otherLanguages
        case .oneWord, .singleLetter, .orderPair, .oldFrequentWord, .commonWord: .oneWord
        }
    }

    /// The order of the report: declaration order.
    package static func < (lhs: Self, rhs: Self) -> Bool {
        let all = Self.allCases
        return (all.firstIndex(of: lhs) ?? 0) < (all.firstIndex(of: rhs) ?? 0)
    }
}

/// Two messages a question must list in this order, and the statement that says so.
package struct OrderedPair: Sendable, Hashable {
    /// The message that must come first.
    package let first: MessageID
    /// The message that must come after it.
    package let second: MessageID
    /// The spec statement: `R4`, `R5`, ..., or `R10.1` for a worked pair of R10.
    package let statement: String
}

/// The kinds of search the report's summary names, in its order.
package enum QueryFamily: String, Sendable, Hashable, CaseIterable {
    /// Several words, typed in the order the answer has them.
    case severalWordsInOrder = "Several words, in the order the answer has them"
    /// Several words, typed in another order.
    case severalWordsInAnotherOrder = "Several words, in another order"
    /// Quoted phrases.
    case exactPhrases = "An exact phrase in quotes"
    /// Other forms of a word.
    case wordForms = "Another form of a word (\"searching\" for \"search\")"
    /// Misspelt words.
    case typingMistakes = "A word with a typing mistake"
    /// Every modifier.
    case filters = "Filters: from, in, with, dates, has, is, -word, mentions"
    /// `OR` and repeated modifiers.
    case boolean = "Either word (OR), and modifiers given twice"
    /// What was searched and what was not.
    case coverage = "What was not searched, said exactly (coverage)"
    /// A word's beginning with `*`.
    case wordBeginnings = "A word's beginning with *"
    /// Answers that are not the newest match.
    case bestAnswerNotNewest = "The best answer is old, rarely opened, or under many newer matches"
    /// People, identifiers and numbers.
    case namesCodesNumbers = "Names, codes and numbers"
    /// German, French, Spanish, Arabic, Chinese, Japanese.
    case otherLanguages = "Other languages"
    /// One word.
    case oneWord = "One word"
}

/// The modifiers of a question, as the generator wrote them; `admits` is the truth of every filter rule.
package struct QueryFilter: Sendable, Hashable {
    /// `from:@handle`.
    package var from: PersonID?
    /// `in:#channel` or `in:@handle`.
    package var conversation: ConversationID?
    /// `with:@handle`: a direct conversation with them, or a thread they wrote in.
    package var with: PersonID?
    /// `before:day`: earlier than the day's start.
    package var before: CivilDay?
    /// `after:day`: from the start of the next day.
    package var after: CivilDay?
    /// `on:day`.
    package var on: CivilDay?
    /// `during:month` or `during:year`: these days, inclusive.
    package var during: ClosedRange<CivilDay>?
    /// `has:link`.
    package var hasLink = false
    /// `has:file`.
    package var hasFile = false
    /// `is:thread`: a reply in a thread, or a root that has replies (Q table).
    package var isThread = false
    /// `has:image`.
    package var hasImage = false
    /// `has:reaction`.
    package var hasReaction = false
    /// `has:pin`: pinned now.
    package var hasPin = false
    /// `is:dm`: in a direct conversation.
    package var isDirect = false
    /// `mentions:@handle`: the message pills them (its structured mentions, not its text).
    package var mentions: PersonID?
    /// `mentions:me`: the viewer's pill, `@room`, or the viewer's name as a word (the highlight Fabric already decides).
    package var mentionsMe = false

    /// No modifiers.
    package init() {}

    /// Whether any modifier is set.
    package var isEmpty: Bool { self == QueryFilter() }

    /// Whether `message` is inside every modifier.
    package func admits(_ message: Message, in corpus: Corpus, threads: ThreadIndex) -> Bool {
        let day = corpus.clock.day(containing: message.time)
        if let from, message.sender != from { return false }
        if let conversation, message.conversation != conversation { return false }
        if let with, !threads.isWith(with, message, in: corpus) { return false }
        if let before, day >= before { return false }
        if let after, day <= after { return false }
        if let on, day != on { return false }
        if let during, !during.contains(day) { return false }
        if hasLink, !message.hasLink { return false }
        if hasFile, message.attachments.isEmpty { return false }
        if hasImage, !message.attachments.contains(where: { $0.kind == .image }) { return false }
        if hasReaction, message.reactions.isEmpty { return false }
        if hasPin, !message.isPinned { return false }
        if isThread, !message.isInThread { return false }
        if isDirect, !corpus.isDirect(message) { return false }
        if let mentions, !message.mentions.contains(mentions) { return false }
        if mentionsMe, !Self.mentionsViewer(message, in: corpus) { return false }
        return true
    }
}

extension QueryFilter {
    /// Whether `message` mentions the viewer: their pill, `@room`, or their handle as a word (the local part of their
    /// user ID, which is also their first name).
    static func mentionsViewer(_ message: Message, in corpus: Corpus) -> Bool {
        message.mentions.contains(corpus.viewer.id) || message.mentionsEveryone
            || ReferenceText.foldedWords(of: message.text).contains(corpus.viewer.handle)
    }
}

/// Who wrote in each thread, for `with:`.
package struct ThreadIndex: Sendable {
    /// The senders of each thread, root and replies, by root.
    private let writers: [MessageID: Set<PersonID>]

    /// The threads of `corpus`.
    package init(_ corpus: Corpus) {
        var writers: [MessageID: Set<PersonID>] = [:]
        for message in corpus.messages {
            if let root = message.threadRoot {
                writers[root, default: []].insert(message.sender)
            }
        }
        for root in Array(writers.keys) {
            if let message = corpus.message(root) {
                writers[root, default: []].insert(message.sender)
            }
        }
        self.writers = writers
    }

    /// Whether `root` has replies.
    package func hasReplies(_ root: MessageID) -> Bool {
        writers[root] != nil
    }

    /// Whether `message` is with `person`: in a direct conversation they belong to, or in a thread they wrote in.
    package func isWith(_ person: PersonID, _ message: Message, in corpus: Corpus) -> Bool {
        let conversation = corpus.conversation(message.conversation)
        if conversation.kind == .direct, conversation.members.contains(person) {
            return true
        }
        let root = message.threadRoot ?? message.id
        return writers[root]?.contains(person) ?? false
    }
}
