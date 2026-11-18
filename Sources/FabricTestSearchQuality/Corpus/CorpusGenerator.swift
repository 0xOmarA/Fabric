/// Writes a company's chat of a given size from a seed: the fixed cast and conversations, the planted messages of every
/// question (`QueryBook`) graded by construction, and seeded filler around them over two years.
///
/// ```swift
/// let corpus = CorpusGenerator.make(size: .small)
/// ```
package enum CorpusGenerator {
    /// The default seed.
    package static let defaultSeed: UInt64 = 20_261_116

    /// The viewer's time zone, with summer time, so a reading in UTC is wrong near midnight (Q12).
    package static let clock = ViewerClock(timeZone: "Europe/Berlin")

    /// The last local day of every corpus: 2026-11-16. "Now" is its end.
    package static let lastDay = CivilDay(year: 2026, month: 11, day: 16)
    /// How many days the corpus spans.
    package static let spanDays = 730

    /// The corpus of `size` messages from `seed`. A size below the planted messages' count gives the planted messages
    /// alone.
    package static func make(size: CorpusSize, seed: UInt64 = defaultSeed) throws(CorpusFailure) -> Corpus {
        try make(messageCount: size.messages, seed: seed)
    }

    /// The corpus of `messageCount` messages from `seed`.
    package static func make(messageCount: Int, seed: UInt64 = defaultSeed) throws(CorpusFailure) -> Corpus {
        var cast = Cast.make(seed: seed)
        let drafts = QueryBook.drafts()
        let planted = try Planting.place(drafts, cast: &cast)
        let now = clock.start(of: lastDay.adding(1))
        let skeleton = Corpus(
            seed: seed, people: cast.people, conversations: cast.finishedConversations(),
            messages: withReplyCounts(planted.messages.sorted(by: Self.chronological)), queries: [],
            now: now, clock: clock)
        let queries = Planting.grade(drafts, planted: planted, in: skeleton)
        let anchors = Set(queries.filter { $0.queryClass.isGraded }.flatMap(\.anchorWords).flatMap { ReferenceText.lemmas(of: $0) })
        var filler = FillerWriter(seed: seed, cast: cast, anchors: anchors, now: now)
        let fillerMessages = Self.withAvailability(filler.write(count: max(0, messageCount - planted.messages.count)), cast: cast, seed: seed)
        let messages = Self.withReplyCounts((planted.messages + fillerMessages).sorted(by: Self.chronological))
        return Corpus(
            seed: seed, people: cast.people, conversations: cast.finishedConversations(), messages: messages, queries: queries, now: now,
            clock: clock)
    }

    /// Filler `messages` with what this Mac holds of them: older history of `CoverageQuestions.heldBack`'s conversations
    /// not downloaded, three in ten of `waitingForKeys`'s messages waiting for keys, three in ten of `neverReadable`'s
    /// never readable. Its own stream of chance, so the filler's text does not change.
    private static func withAvailability(_ messages: [Message], cast: Cast, seed: UInt64) -> [Message] {
        var random = SeededRandom(seed: seed, stream: "availability")
        let names = cast.conversations.map(\.name)
        return messages.map { message in
            let name = names[message.conversation.index]
            if let days = CoverageQuestions.heldBack[name], message.time < clock.start(of: lastDay.adding(-days)) {
                return message.with(.notDownloaded)
            }
            if CoverageQuestions.waitingForKeys.contains(name), random.chance(0.3) {
                return message.with(.waitingForKeys)
            }
            if CoverageQuestions.neverReadable.contains(name), random.chance(0.3) {
                return message.with(.neverReadable)
            }
            return message
        }
    }

    /// `messages` with each thread's first message carrying its reply count.
    private static func withReplyCounts(_ messages: [Message]) -> [Message] {
        let counts = messages.reduce(into: [MessageID: Int]()) { counts, message in
            if let root = message.threadRoot {
                counts[root, default: 0] += 1
            }
        }
        return messages.map { message in counts[message.id].map(message.withReplies) ?? message }
    }

    /// Oldest first, then by id.
    private static func chronological(_ lhs: Message, _ rhs: Message) -> Bool {
        (lhs.time, lhs.id) < (rhs.time, rhs.id)
    }
}

/// Why a corpus could not be written: the question book names a person or conversation the cast lacks.
package enum CorpusFailure: Error, Sendable, Equatable {
    /// The handle or conversation name.
    case unknownName(String)
}

/// The three sizes of the brief: 10,000 in the everyday run, 100,000 in the lead's check, 1,000,000 on request.
package enum CorpusSize: Sendable, CaseIterable, CustomStringConvertible {
    /// 10,000 messages.
    case small
    /// 100,000 messages.
    case medium
    /// 1,000,000 messages.
    case large

    /// Its message count.
    package var messages: Int {
        switch self {
        case .small: 10_000
        case .medium: 100_000
        case .large: 1_000_000
        }
    }

    /// `10k`, `100k`, `1m`.
    package var description: String {
        switch self {
        case .small: "10k"
        case .medium: "100k"
        case .large: "1m"
        }
    }
}

/// People and conversations while the corpus is built.
struct Cast {
    /// Everyone, the viewer first.
    var people: [Person]
    /// By handle.
    var byHandle: [String: PersonID]
    /// Conversations under construction.
    var conversations: [ConversationDraft]
    /// By name (`general`, `@handle`).
    var byName: [String: Int]

    /// One conversation under construction.
    struct ConversationDraft {
        /// Its kind.
        let kind: ConversationKind
        /// Its name.
        let name: String
        /// Its members.
        var members: Set<PersonID>
        /// The viewer's open days.
        let openDays: Int
        /// How much filler it gets, relative to the others.
        let activity: Double
    }

    /// The conversations as the corpus keeps them.
    func finishedConversations() -> [Conversation] {
        conversations.enumerated().map { index, draft in
            Conversation(
                id: ConversationID(index), kind: draft.kind, name: draft.name, members: draft.members.sorted(), isEncrypted: draft.kind != .channel,
                openDays: draft.openDays)
        }
    }

    /// The person `handle`; a planted message names only people of the cast.
    func person(_ handle: String) throws(CorpusFailure) -> PersonID {
        guard let id = byHandle[handle] else {
            throw .unknownName(handle)
        }
        return id
    }

    /// The conversation `name`, made (a direct conversation with the viewer) when it is `@handle` and does not exist.
    mutating func conversation(_ name: String) throws(CorpusFailure) -> ConversationID {
        if let index = byName[name] {
            return ConversationID(index)
        }
        guard name.hasPrefix("@") else {
            throw .unknownName(name)
        }
        let other = try person(String(name.dropFirst()))
        conversations.append(ConversationDraft(kind: .direct, name: String(name.dropFirst()), members: [PersonID(0), other], openDays: 1, activity: 0.5))
        byName[name] = conversations.count - 1
        return ConversationID(conversations.count - 1)
    }

    /// The cast of `seed`.
    static func make(seed: UInt64) -> Cast {
        var random = SeededRandom(seed: seed, stream: "cast")
        var people: [Person] = []
        var byHandle: [String: PersonID] = [:]
        func add(_ name: String, _ handle: String) {
            let id = PersonID(people.count)
            people.append(Person(id: id, displayName: name, handle: handle))
            byHandle[handle] = id
        }
        for person in CompanyCast.fixed {
            add(person.name, person.handle)
        }
        while people.count < CompanyCast.headcount {
            let first = random.pick(CompanyCast.firstNames)
            let last = random.pick(CompanyCast.lastNames)
            var handle = (String(first.prefix(1)) + last).lowercased()
            var suffix = 2
            while byHandle[handle] != nil {
                handle = (String(first.prefix(1)) + last).lowercased() + "\(suffix)"
                suffix += 1
            }
            add("\(first) \(last)", handle)
        }
        let viewer = PersonID(0)
        let strangerID = byHandle[CompanyCast.stranger] ?? viewer
        let everyone = people.map(\.id).filter { $0 != strangerID }
        var conversations: [ConversationDraft] = []
        var byName: [String: Int] = [:]
        func members(_ count: Int) -> Set<PersonID> {
            var chosen: Set<PersonID> = [viewer]
            while chosen.count < count {
                chosen.insert(random.pick(everyone))
            }
            return chosen
        }
        for (rank, channel) in CompanyCast.channels.enumerated() {
            let size = channel.name == "general" ? everyone.count : random.within(8...70)
            conversations.append(
                ConversationDraft(kind: .channel, name: channel.name, members: members(size), openDays: channel.openDays, activity: 1.0 / Double(rank + 2)))
            byName[channel.name] = conversations.count - 1
        }
        for (rank, group) in CompanyCast.privateGroups.enumerated() {
            conversations.append(
                ConversationDraft(kind: .privateGroup, name: group.name, members: members(random.within(4...12)), openDays: group.openDays,
                    activity: 0.2 / Double(rank + 1)))
            byName[group.name] = conversations.count - 1
        }
        let staffDirect = CompanyCast.fixed.map(\.handle).filter { $0 != "robin" && $0 != CompanyCast.stranger }
        for handle in staffDirect {
            guard let other = byHandle[handle] else { continue }
            let rare = handle == "ipetrov" || handle == "cvidal"
            conversations.append(ConversationDraft(kind: .direct, name: handle, members: [viewer, other], openDays: rare ? 0 : 5, activity: rare ? 0.02 : 0.15))
            byName["@" + handle] = conversations.count - 1
        }
        for person in people.dropFirst(CompanyCast.fixed.count).prefix(20) {
            conversations.append(ConversationDraft(kind: .direct, name: person.handle, members: [viewer, person.id], openDays: 1, activity: 0.05))
            byName["@" + person.handle] = conversations.count - 1
        }
        for group in 0..<6 {
            let others = people.dropFirst(CompanyCast.fixed.count + 20 + 3 * group).prefix(3).map(\.id)
            let name = others.map { people[$0.index].handle }.joined(separator: ",")
            conversations.append(ConversationDraft(kind: .direct, name: name, members: Set([viewer] + others), openDays: 2, activity: 0.04))
            byName["@" + name] = conversations.count - 1
        }
        return Cast(people: people, byHandle: byHandle, conversations: conversations, byName: byName)
    }
}

/// Places the planted messages and grades them.
enum Planting {
    /// The planted messages and, by question, the ids of its messages in order.
    struct Placed {
        /// Every planted message.
        let messages: [Message]
        /// Each question's message ids, in draft order.
        let ids: [[MessageID]]
        /// Each question's resolved filter.
        let filters: [QueryFilter]
        /// Each question's typed text.
        let texts: [String]
    }

    /// The id of question `index`.
    static func questionID(_ index: Int) -> String {
        let digits = String(index + 1)
        return "q" + String(repeating: "0", count: max(0, 3 - digits.count)) + digits
    }

    /// Resolves every draft's names, times and threads.
    static func place(_ drafts: [QueryDraft], cast: inout Cast) throws(CorpusFailure) -> Placed {
        var messages: [Message] = []
        var ids: [[MessageID]] = []
        var filters: [QueryFilter] = []
        var texts: [String] = []
        for (index, draft) in drafts.enumerated() {
            let question = questionID(index)
            let own = draft.messages.indices.map { MessageID("p\(question.dropFirst())-\($0)") }
            for (offset, planted) in draft.messages.enumerated() {
                let conversation = try cast.conversation(planted.conversation)
                let sender = try cast.person(planted.sender)
                cast.conversations[conversation.index].members.insert(sender)
                let root: MessageID? =
                    switch planted.thread {
                    case .none: nil
                    case .reply(let position): own[position]
                    }
                let time = CorpusGenerator.clock.time(of: CorpusGenerator.lastDay.adding(-planted.age), minute: planted.minute)
                messages.append(
                    Message(id: own[offset], conversation: conversation, sender: sender, time: time, text: planted.text, threadRoot: root,
                        attachments: planted.files.map(Attachment.init), mentions: try planted.mentions.map(cast.person),
                        mentionsEveryone: planted.mentionsEveryone, reactions: planted.reactions.map { Reaction(emoji: $0, people: [PersonID(0)]) },
                        isPinned: planted.pinned, history: planted.history, availability: planted.availability))
            }
            ids.append(own)
            let (filter, rendered) = try resolve(draft.filter, cast: &cast)
            filters.append(filter)
            let parts = [draft.search] + rendered + draft.excluded.map { "-" + $0 }
            texts.append(parts.joined(separator: " "))
        }
        return Placed(messages: messages, ids: ids, filters: filters, texts: texts)
    }

    /// The filter of `draft` and its modifiers as typed.
    private static func resolve(_ draft: FilterDraft, cast: inout Cast) throws(CorpusFailure) -> (QueryFilter, [String]) {
        var filter = QueryFilter()
        var text: [String] = []
        func day(_ age: Int) -> CivilDay { CorpusGenerator.lastDay.adding(-age) }
        if let from = draft.from {
            filter.from = try cast.person(from)
            text.append("from:@\(from)")
        }
        if let name = draft.conversation {
            filter.conversation = try cast.conversation(name)
            text.append(name.hasPrefix("@") ? "in:\(name)" : "in:#\(name)")
        }
        if let with = draft.with {
            filter.with = try cast.person(with)
            text.append("with:@\(with)")
        }
        if let age = draft.before {
            filter.before = day(age)
            text.append("before:\(day(age))")
        }
        if let age = draft.after {
            filter.after = day(age)
            text.append("after:\(day(age))")
        }
        if let age = draft.on {
            filter.on = day(age)
            text.append("on:\(day(age))")
        }
        if let age = draft.duringMonth {
            let (year, month, _) = day(age).civil
            let first = CivilDay(year: year, month: month, day: 1)
            let next = month == 12 ? CivilDay(year: year + 1, month: 1, day: 1) : CivilDay(year: year, month: month + 1, day: 1)
            filter.during = first...next.adding(-1)
            text.append("during:\(first.monthText)")
        }
        if let age = draft.duringYear {
            let year = day(age).civil.year
            filter.during = CivilDay(year: year, month: 1, day: 1)...CivilDay(year: year, month: 12, day: 31)
            text.append("during:\(year)")
        }
        if draft.hasLink {
            filter.hasLink = true
            text.append("has:link")
        }
        if draft.hasFile {
            filter.hasFile = true
            text.append("has:file")
        }
        if draft.isThread {
            filter.isThread = true
            text.append("is:thread")
        }
        if draft.hasImage {
            filter.hasImage = true
            text.append("has:image")
        }
        if draft.hasReaction {
            filter.hasReaction = true
            text.append("has:reaction")
        }
        if draft.hasPin {
            filter.hasPin = true
            text.append("has:pin")
        }
        if draft.isDirect {
            filter.isDirect = true
            text.append("is:dm")
        }
        if let handle = draft.mentions {
            filter.mentions = try cast.person(handle)
            text.append("mentions:@\(handle)")
        }
        if draft.mentionsMe {
            filter.mentionsMe = true
            text.append("mentions:me")
        }
        return (filter, text)
    }

    /// The graded questions. A draft's own grades stand; a filter question's messages without a grade are graded by
    /// the filter (every admitted message is an answer: a filter question judges the set, and its order is judged by
    /// the order questions; the rest are outside);
    /// and for a question with word boundaries, every other question's planted message holding its words is graded
    /// by the reference reading (`ReferenceText`): every word whole is "mentions", a word only at a beginning or
    /// inside is the trap it is, a phrase question's words not as the phrase is outside.
    static func grade(_ drafts: [QueryDraft], planted: Placed, in skeleton: Corpus) -> [GradedQuery] {
        let threads = ThreadIndex(skeleton)
        let words = Dictionary(uniqueKeysWithValues: planted.messages.map { ($0.id, ReferenceText.words(of: $0.text)) })
        let folded = planted.messages.map { ReferenceText.fold($0.text) }
        return drafts.enumerated().map { index, draft in
            let ids = planted.ids[index]
            let filter = planted.filters[index]
            var grades: [MessageID: Grade] = [:]
            for (offset, message) in draft.messages.enumerated() {
                if let grade = message.grade {
                    grades[ids[offset]] = grade
                }
            }
            if !filter.isEmpty || !draft.excluded.isEmpty {
                let excluded = draft.excluded.map(ReferenceText.fold)
                let admitted = ids.filter { id in
                    guard grades[id] == nil, let message = skeleton.message(id) else { return false }
                    let holdsExcluded = (words[id] ?? []).contains { excluded.contains($0.folded) }
                    return filter.admits(message, in: skeleton, threads: threads) && !holdsExcluded
                }
                for id in ids where grades[id] == nil {
                    grades[id] = admitted.contains(id) ? .answer : .outsideQuery
                }
            }
            let queryClass = draft.queryClass
            if queryClass.isGraded, queryClass.hasWordBoundaries {
                let terms = draft.words.flatMap(ReferenceText.foldedWords)
                let prefix = draft.search.hasSuffix("*")
                let own = Set(ids)
                let stems = terms.map(Self.stems)
                for (position, message) in planted.messages.enumerated() where !own.contains(message.id) && message.history == .original {
                    let text = folded[position]
                    guard stems.allSatisfy({ $0.contains { text.contains($0) } }),
                        let grade = crossGrade(terms, phrases: draft.phrases, prefix: prefix, words: words[message.id] ?? []) else { continue }
                    grades[message.id] = grade
                }
            }
            return GradedQuery(
                id: questionID(index), queryClass: queryClass, text: planted.texts[index], grades: grades, filter: filter, words: draft.words,
                phrases: draft.phrases.map { $0.flatMap(ReferenceText.foldedWords) }, excluded: draft.excluded,
                orderedPairs: draft.pairs.map { OrderedPair(first: ids[$0.first], second: ids[$0.second], statement: $0.statement) },
                anchorWords: draft.anchorWords)
        }
    }

    /// What a text holding `term` in any of its forms (`ReferenceText.match`) must hold as characters: the term, or one
    /// of its lemmas without a final "e" or "y" ("not" for "noting", "stud" for "studies").
    private static func stems(_ term: String) -> [String] {
        [term] + ReferenceText.lemmas(of: term).map { $0.hasSuffix("e") || $0.hasSuffix("y") ? String($0.dropLast()) : $0 }.filter { !$0.isEmpty }
    }

    /// The grade of another question's message for `terms`, or nil when it lacks a term.
    private static func crossGrade(_ terms: [String], phrases: [[String]], prefix: Bool, words: [ReferenceText.Word]) -> Grade? {
        var worst = ReferenceText.WordMatch.whole
        for term in terms {
            guard let match = ReferenceText.bestMatch(of: term, in: words) else {
                return nil
            }
            worst = max(worst, match)
        }
        switch worst {
        case .whole:
            return phrases.allSatisfy { ReferenceText.holdsPhrase($0, in: words) } ? .mentions : .outsideQuery
        case .beginning:
            return prefix ? .mentions : .wordBeginning
        case .inside:
            return .insideWord
        }
    }
}
