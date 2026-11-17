/// Writes the everyday chat around the planted messages: seeded, oldest first, over the corpus's two years. The
/// filler of a seed is the same whatever else changes in the corpus: its draws come from its own stream.
struct FillerWriter {
    /// Draws of the filler.
    private var random: SeededRandom
    /// The people and conversations.
    private let cast: Cast
    /// Lemmas of every question's own words: a typing mistake that would make one is not made.
    private let anchors: Set<String>
    /// The end of the corpus.
    private let now: Int64
    /// Conversations weighted by activity.
    private let conversationTable: [Double]
    /// Who may write filler in each conversation.
    private let writers: [[PersonID]]
    /// People whose names filler may write (neither the viewer, nor a searched name, nor the stranger).
    private let nameable: [PersonID]
    /// Each conversation's recent top-level filler, for replies.
    private var recentRoots: [[MessageID]]
    /// Each conversation's last filler text, for quotes.
    private var lastText: [String?]
    /// Parsed templates by language.
    private let templates: [FillerLanguage: [[TemplatePart]]]
    /// Zipf tables of the word lists.
    private let zipf: ZipfTables

    /// A writer for `cast` from `seed`.
    init(seed: UInt64, cast: Cast, anchors: Set<String>, now: Int64) {
        random = SeededRandom(seed: seed, stream: "filler")
        self.cast = cast
        self.anchors = anchors
        self.now = now
        conversationTable = Self.cumulativeShares(cast.conversations.map(\.activity))
        let stranger = cast.byHandle[CompanyCast.stranger]
        writers = cast.conversations.map { draft in
            let frequent = QueryBook.frequent.contains(draft.name)
            return draft.members.sorted().filter { $0 != stranger && ($0.index != 0 || frequent) }
        }
        nameable = cast.people.map(\.id).filter { !CompanyCast.searchedNames.contains($0.index) && $0.index != 0 && $0 != stranger }
        recentRoots = Array(repeating: [], count: cast.conversations.count)
        lastText = Array(repeating: nil, count: cast.conversations.count)
        var parsed: [FillerLanguage: [[TemplatePart]]] = [:]
        for language in FillerLanguage.allCases {
            parsed[language] = FillerLexicon.templates(language).map(TemplatePart.parse)
        }
        templates = parsed
        zipf = ZipfTables()
    }

    /// A year in milliseconds.
    private static let yearMilliseconds: Int64 = 365 * 86_400_000

    /// What people wrote while the company still tracked work in Trello, which it left a year before the corpus ends:
    /// "trello" is in about one filler message in ten (at 100,000 and 1,000,000 messages, one message in ten; the
    /// planted messages dilute it at 10,000), every one of them older than a year (the query the first page's bound
    /// is weakest on, search-engine-options section 4).
    static let oldTrackerNotes = [" (card is on the trello board)", ", moved it in trello", ", see the trello card", " – trello has the details"]

    /// The running sums of `weights` divided by their total, the last one 1.
    private static func cumulativeShares(_ weights: [Double]) -> [Double] {
        /// The sum of the weights.
        let total = weights.reduce(0, +)
        return weights.indices.map { weights[0...$0].reduce(0, +) / total }
    }

    /// `count` filler messages, oldest first.
    mutating func write(count: Int) -> [Message] {
        let start = CorpusGenerator.clock.start(of: CorpusGenerator.lastDay.adding(1 - CorpusGenerator.spanDays))
        let span = UInt64(now - start)
        var times = (0..<count).map { _ in start + Int64(random.next() % span) }
        times.sort()
        var messages: [Message] = []
        messages.reserveCapacity(count)
        for (index, time) in times.enumerated() {
            messages.append(message(index, at: time))
        }
        return messages
    }

    /// Filler message `index`.
    private mutating func message(_ index: Int, at time: Int64) -> Message {
        let id = MessageID("f\(index)")
        let conversation = pickConversation()
        let candidates = writers[conversation].isEmpty ? [PersonID(1)] : writers[conversation]
        let sender = random.pick(candidates)
        let language = language(of: conversation)
        var mentions: [PersonID] = []
        var text: String
        if language == .english, let quoted = lastText[conversation], random.chance(0.03) {
            text = "> \(quoted.prefix(60))\n\(random.pick(FillerLexicon.quoteReplies))"
        } else {
            let choices = templates[language] ?? []
            text = choices.isEmpty ? "" : render(random.pick(choices), mentions: &mentions)
            if language == .english {
                text = withTypingMistakes(text)
            }
        }
        var root: MessageID?
        if !recentRoots[conversation].isEmpty, random.chance(0.15) {
            root = random.pick(recentRoots[conversation])
        } else {
            recentRoots[conversation].append(id)
            if recentRoots[conversation].count > 8 {
                recentRoots[conversation].removeFirst()
            }
        }
        lastText[conversation] = text
        if language == .english, !text.hasPrefix(">"), time < now - Self.yearMilliseconds, random.chance(0.23) {
            text += random.pick(Self.oldTrackerNotes)
        }
        let attachments = random.chance(0.03) ? [Attachment(name: fileName())] : []
        let reactions = random.chance(0.12) ? [Reaction(emoji: random.pick(FillerLexicon.emoji), people: [random.pick(candidates)])] : []
        let pinned = random.chance(0.004)
        var history = MessageHistory.original
        if random.chance(0.007) {
            history = .deleted(previous: text)
            text = ""
        } else if random.chance(0.03) {
            history = .edited(previous: text + " (typo)")
        }
        return Message(
            id: id, conversation: ConversationID(conversation), sender: sender, time: time, text: text, threadRoot: root, attachments: attachments,
            mentions: mentions, reactions: reactions, isPinned: pinned, history: history)
    }

    /// A conversation by activity.
    private mutating func pickConversation() -> Int {
        let target = Double(random.next() >> 11) / Double(1 << 53)
        var low = 0
        var high = conversationTable.count - 1
        while low < high {
            let middle = (low + high) / 2
            if conversationTable[middle] < target {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }

    /// The language of a message in `conversation`: an office's own language three times in four, elsewhere English
    /// but one message in a hundred.
    private mutating func language(of conversation: Int) -> FillerLanguage {
        if let office = CompanyCast.officeLanguages[cast.conversations[conversation].name] {
            return random.chance(0.75) ? office : .english
        }
        return random.chance(0.01) ? random.pick(Array(FillerLanguage.allCases.dropFirst())) : .english
    }

    /// `template` with its slots drawn.
    private mutating func render(_ template: [TemplatePart], mentions: inout [PersonID]) -> String {
        var text = ""
        for part in template {
            switch part {
            case .literal(let literal): text += literal
            case .slot(let slot): text += fill(slot, mentions: &mentions)
            }
        }
        return text
    }

    /// One slot's words.
    private mutating func fill(_ slot: String, mentions: inout [PersonID]) -> String {
        switch slot {
        case "comp", "comp2": return FillerLexicon.components[zipf.components.draw(&random)]
        case "thing": return FillerLexicon.things[zipf.things.draw(&random)]
        case "verb": return FillerLexicon.verbs[zipf.verbs.draw(&random)].0
        case "verbed": return FillerLexicon.verbs[zipf.verbs.draw(&random)].1
        case "verbing": return FillerLexicon.verbs[zipf.verbs.draw(&random)].2
        case "adj": return FillerLexicon.adjectives[zipf.adjectives.draw(&random)]
        case "status": return random.pick(FillerLexicon.statuses)
        case "meeting": return random.pick(FillerLexicon.meetings)
        case "day": return random.pick(FillerLexicon.days)
        case "time": return random.pick(FillerLexicon.times)
        case "platform": return random.pick(FillerLexicon.platforms)
        case "emoji": return FillerLexicon.emoji[zipf.emoji.draw(&random)]
        case "num": return String(random.within(2...500))
        case "ms", "ms2": return String(random.within(100...999))
        case "pr": return "PR-\(random.within(1_000...3_999))"
        case "ticket": return "ENG-\(random.within(1_000...3_999))"
        case "ident": return FillerLexicon.identifiers[zipf.identifiers.draw(&random)]
        case "path": return "\(random.pick(FillerLexicon.folders))/\(random.pick(FillerLexicon.files)).\(random.pick(FillerLexicon.extensions))"
        case "link": return "https://\(random.pick(FillerLexicon.hosts))/\(random.pick(FillerLexicon.files))/\(random.within(100...99_999))"
        case "name":
            let person = cast.people[random.pick(nameable).index]
            return String(person.displayName.split(separator: " ").first ?? "")
        case "mention":
            let person = random.pick(nameable)
            mentions.append(person)
            return "@" + cast.people[person.index].displayName
        default:
            return "{\(slot)}"
        }
    }

    /// `text` with a typing mistake in about one word of fifty that has five letters or more: two letters swapped,
    /// one dropped or one doubled. A mistake that would write a question's own word is not made.
    private mutating func withTypingMistakes(_ text: String) -> String {
        var words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        for index in words.indices where words[index].count >= 5 && words[index].allSatisfy(\.isLetter) && random.chance(0.02) {
            var letters = Array(words[index])
            let position = random.within(1...(letters.count - 2))
            switch random.below(3) {
            case 0: letters.swapAt(position, position + 1)
            case 1: letters.remove(at: position)
            default: letters.insert(letters[position], at: position)
            }
            let mistaken = String(letters)
            if ReferenceText.lemmas(of: ReferenceText.fold(mistaken)).isDisjoint(with: anchors) {
                words[index] = mistaken
            }
        }
        return words.joined(separator: " ")
    }

    /// An attachment's name.
    private mutating func fileName() -> String {
        let component = FillerLexicon.components[zipf.components.draw(&random)].replacing(" ", with: "-")
        return random.chance(0.5) ? "\(component)-screenshot.png" : "\(component)-\(random.within(1...40)).pdf"
    }
}

/// The Zipf tables of the word lists, built once per writer.
private struct ZipfTables {
    /// Components.
    let components = ZipfTable(count: FillerLexicon.components.count)
    /// Things.
    let things = ZipfTable(count: FillerLexicon.things.count)
    /// Verbs.
    let verbs = ZipfTable(count: FillerLexicon.verbs.count)
    /// Adjectives.
    let adjectives = ZipfTable(count: FillerLexicon.adjectives.count)
    /// Emoji.
    let emoji = ZipfTable(count: FillerLexicon.emoji.count)
    /// Identifiers.
    let identifiers = ZipfTable(count: FillerLexicon.identifiers.count)
}

/// One part of a parsed template.
enum TemplatePart: Sendable {
    /// Text as written.
    case literal(String)
    /// A slot's name, written `{name}`.
    case slot(String)

    /// The parts of `template`.
    static func parse(_ template: String) -> [TemplatePart] {
        var parts: [TemplatePart] = []
        var current = ""
        var inSlot = false
        for character in template {
            if character == "{", !inSlot {
                if !current.isEmpty { parts.append(.literal(current)) }
                current = ""
                inSlot = true
            } else if character == "}", inSlot {
                parts.append(.slot(current))
                current = ""
                inSlot = false
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { parts.append(.literal(current)) }
        return parts
    }
}
