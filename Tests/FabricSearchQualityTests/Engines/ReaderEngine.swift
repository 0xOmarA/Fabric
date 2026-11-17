import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestSearchQuality
import Foundation
import NaturalLanguage
import Synchronization

@testable import FabricSearch
@testable import FabricSearchEngine

/// The new engine's reader (`SearchFileReader`) behind the yardstick's protocol: the corpus written into a search file
/// of `SearchFileModule`'s schema over the FTS5 bridge (unsealed: the file layer changes no statement), the question
/// typed as the person typed it, parsed and resolved by the query language (`SearchQueryParser`, a resolver over the
/// corpus's people and conversations), built into the engine's query (`EngineQueryBuilder`) and paged by the reader.
///
/// Two stand-ins, both the reader's neighbours' and not the reader's: the analyser (`search-analyzer` has not landed)
/// is a small one here, words as runs of letters and digits, folded, each with the system tagger's lemma as its form
/// where it differs; and the account store agrees with every hit (the corpus has no store).
final class ReaderEngine: SearchEngineUnderTest {
    /// The search file and everything a page reads, behind one lock (a connection is not `Sendable`).
    private let state: Mutex<ReaderEngineState>
    /// The corpus's people and conversations, for the query language.
    private let directory: CorpusDirectory
    /// When "today" is, for dates (the corpus's end, in UTC as its dates are).
    private let dates: QueryDateContext
    /// Questions the reader could not take, and why, by question text.
    let gaps = Mutex<[String: String]>([:])

    /// The engine over `corpus`, its file in a new folder of the process's scratch folder.
    static func make(_ corpus: Corpus) throws -> ReaderEngine {
        let root = try TestScratch.processFolder().appending(path: "reader-engine-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = try ReaderEngineFile(path: root.appending(path: "search.sqlite").path(percentEncoded: false))
        try file.fill(corpus)
        return ReaderEngine(file: file, directory: CorpusDirectory(corpus), corpus: corpus)
    }

    /// An engine over a filled file.
    private init(file: sending ReaderEngineFile, directory: CorpusDirectory, corpus: Corpus) {
        state = Mutex(ReaderEngineState(file: file, use: directory.use(corpus), now: corpus.now))
        self.directory = directory
        dates = QueryDateContext(now: Date(timeIntervalSince1970: Double(corpus.now) / 1_000), timeZone: TimeZone(identifier: "UTC") ?? .gmt)
    }

    /// One page of `request`.
    func page(_ request: YardstickRequest) async throws -> YardstickPage {
        let parsed = SearchQueryParser.parse(request.query, dates: dates)
        let resolved = await parsed.resolved(by: directory)
        guard let structured = resolved.structured, !structured.isEmpty else {
            gaps.withLock { $0[request.query] = "unresolved or empty" }
            return YardstickPage(hits: [], next: nil, work: .none)
        }
        let sort: SearchSort =
            switch request.order {
            case .relevant: .relevance
            case .newest: .newest
            case .oldest: .oldest
            }
        let query: EngineQuery
        do {
            query = try EngineQueryBuilder(analyzer: YardstickAnalyzer(), with: directory).query(structured, sort: sort, scope: .account)
        } catch {
            gaps.withLock { $0[request.query] = "\(error)" }
            return YardstickPage(hits: [], next: nil, work: .none)
        }
        let messages = directory.messages
        return try state.withLock { state in try state.page(query, after: request.after, messages: messages) }
    }
}

/// What the engine's lock guards.
final class ReaderEngineState {
    /// The search file.
    let file: ReaderEngineFile
    /// The viewer's use facts.
    let use: UseFacts
    /// The corpus's end, for ages.
    let now: Int64
    /// Cursors handed out, by token.
    var cursors: [String: EngineCursor] = [:]

    /// State over a filled file.
    init(file: ReaderEngineFile, use: UseFacts, now: Int64) {
        self.file = file
        self.use = use
        self.now = now
    }

    /// One page of `query` after the cursor named `after`.
    func page(_ query: EngineQuery, after: YardstickCursor?, messages: [EventId: MessageID]) throws -> YardstickPage {
        let reader = SearchFileReader(store: file, authority: AgreeingStore(), clock: FixedClock(now: now), words: YardstickAnalyzer())
        let cursor = after.flatMap { cursors[$0.token] }
        let page = try reader.page(EngineRequest(query: query, cursor: cursor, pageSize: 30), use: use)
        var next: YardstickCursor?
        if let more = page.next {
            let token = YardstickCursor(token: UUID().uuidString)
            cursors[token.token] = more
            next = token
        }
        let hits = page.hits.compactMap { hit -> YardstickHit? in
            messages[hit.record.event].map { message in
                YardstickHit(message: message, marks: hit.matches.map { MarkedRange(start: $0.range.lowerBound, length: $0.range.count) })
            }
        }
        return YardstickPage(
            hits: hits, next: next,
            work: CountedWork(
                examined: page.work.matchesScored, steps: page.work.statementSteps, pageRequests: page.work.pageRequests,
                matchesScored: page.work.matchesScored))
    }
}

/// One conversation of the corpus as the resolver reads it.
struct CorpusConversation: Sendable {
    /// Its room ID.
    let room: RoomId
    /// Its name.
    let name: String
    /// Its members' handles.
    let members: Set<String>
    /// Whether it is a direct conversation.
    let direct: Bool
}

/// One person of the corpus as the resolver reads them.
struct CorpusPerson: Sendable {
    /// Their user ID.
    let user: UserId
    /// Their display name.
    let name: String
}

/// The corpus's people, conversations and messages as the query language and the builder ask for them.
struct CorpusDirectory: SearchValueResolver, SearchWithResolving {
    /// The server every corpus identifier names.
    static let server = "yardstick.test"

    /// The people, by handle.
    let people: [String: CorpusPerson]
    /// The viewer.
    let viewer: CorpusPerson
    /// The conversations.
    let conversations: [CorpusConversation]
    /// The roots of the threads each person wrote in.
    let threadsByWriter: [UserId: Set<EventId>]
    /// The corpus message of each event.
    let messages: [EventId: MessageID]

    /// The directory of `corpus`.
    init(_ corpus: Corpus) {
        var people: [String: CorpusPerson] = [:]
        for person in corpus.people {
            people[person.handle] = CorpusPerson(user: Self.user(person), name: person.displayName)
        }
        self.people = people
        viewer = CorpusPerson(user: Self.user(corpus.viewer), name: corpus.viewer.displayName)
        conversations = corpus.conversations.map { conversation in
            CorpusConversation(
                room: Self.room(conversation.id), name: conversation.name, members: Set(conversation.members.map { corpus.person($0).handle }),
                direct: conversation.kind == .direct)
        }
        var threads: [UserId: Set<EventId>] = [:]
        var messages: [EventId: MessageID] = [:]
        for message in corpus.messages {
            messages[Self.event(message.id)] = message.id
            if let root = message.threadRoot {
                threads[Self.user(corpus.person(message.sender)), default: []].insert(Self.event(root))
            }
        }
        threadsByWriter = threads
        self.messages = messages
    }

    /// The user ID of `person`.
    static func user(_ person: Person) -> UserId {
        guard let id = try? UserId("@\(person.handle):\(server)") else {
            preconditionFailure("corpus handles are valid user IDs: \(person.handle)")
        }
        return id
    }

    /// The room ID of conversation `id`.
    static func room(_ id: ConversationID) -> RoomId {
        guard let room = try? RoomId("!c\(id.index):\(server)") else {
            preconditionFailure("corpus conversations are valid room IDs: \(id.index)")
        }
        return room
    }

    /// The event ID of message `id`.
    static func event(_ id: MessageID) -> EventId {
        guard let event = try? EventId("$\(id.raw)") else {
            preconditionFailure("corpus messages are valid event IDs: \(id.raw)")
        }
        return event
    }

    /// The viewer's use facts: conversations opened on 3 of the last 14 days or written in during the last 30 days,
    /// people of a direct conversation (R7, R8).
    func use(_ corpus: Corpus) -> UseFacts {
        let recent = corpus.now - 30 * 86_400_000
        var used = Set(corpus.conversations.filter { $0.openDays >= 3 }.map { Self.room($0.id) })
        for message in corpus.messages where message.sender == corpus.viewer.id && message.time >= recent {
            used.insert(Self.room(message.conversation))
        }
        let partners = corpus.conversations.filter { $0.kind == .direct && $0.members.contains(corpus.viewer.id) }
            .flatMap(\.members).filter { $0 != corpus.viewer.id }.map { Self.user(corpus.person($0)) }
        return UseFacts(me: viewer.user, usedConversations: used, people: Set(partners))
    }

    func resolve(person value: PersonValue) async -> PersonResolution {
        switch value {
        case .me:
            return .person(ResolvedPerson(userID: viewer.user, displayName: viewer.name))
        case .userID(let text):
            return Self.handle(of: text).flatMap { people[$0] }.map { .person(ResolvedPerson(userID: $0.user, displayName: $0.name)) } ?? .notFound
        case .localpart(let handle):
            let bare = handle.hasPrefix("@") ? String(handle.dropFirst()) : handle
            return people[bare].map { .person(ResolvedPerson(userID: $0.user, displayName: $0.name)) } ?? .notFound
        case .name(let name):
            let found = people.values.filter { $0.name.lowercased() == name.lowercased() }.map { ResolvedPerson(userID: $0.user, displayName: $0.name) }
            guard let only = found.first else {
                return .notFound
            }
            return found.count == 1 ? .person(only) : .ambiguous(found)
        }
    }

    func resolve(conversation value: ConversationValue) async -> ConversationResolution {
        let found: [CorpusConversation]
        switch value {
        case .alias(let alias), .name(let alias):
            let bare = alias.trimmingCharacters(in: CharacterSet(charactersIn: "#")).split(separator: ":").first.map(String.init) ?? ""
            found = conversations.filter { $0.name.lowercased() == bare.lowercased() }
        case .roomID(let text):
            found = conversations.filter { $0.room.rawValue == text }
        case .direct(let person):
            guard case .person(let resolved) = await resolve(person: person), let handle = Self.handle(of: resolved.userID.rawValue) else {
                return .notFound
            }
            found = conversations.filter { $0.direct && $0.members.contains(handle) }
        }
        return found.isEmpty ? .notFound : .conversations(found.map { ResolvedConversation(roomID: $0.room, name: $0.name) })
    }

    func directConversations(with person: UserId) -> Set<RoomId> {
        guard let handle = Self.handle(of: person.rawValue) else {
            return []
        }
        return Set(conversations.filter { $0.direct && $0.members.contains(handle) }.map(\.room))
    }

    func threads(writtenBy person: UserId) -> Set<EventId> {
        threadsByWriter[person] ?? []
    }

    /// The handle of a user ID's text (`@handle:server`).
    private static func handle(of userID: String) -> String? {
        userID.dropFirst().split(separator: ":").first.map(String.init)
    }
}

/// The analyser's stand-in for the yardstick: words are runs of letters and digits, folded for case and accents, the
/// accented spelling beside the folded word where they differ, and the system tagger's lemma as the word's form where
/// it differs (M12, as search engine options 3.3 describes the real analyser's forms).
struct YardstickAnalyzer: SearchAnalyzing, SearchWordRanges {
    /// Not the real analyser.
    var revision: AnalyzerRevision { AnalyzerRevision(fabric: 0, systemBuild: "yardstick stand-in") }

    func document(_ text: UserText) -> [IndexToken] {
        let string = text.revealForDisplay()
        let lemmas = Self.lemmas(of: string)
        return Self.words(of: string).enumerated().flatMap { position, word in
            Self.tokens(of: word.text, form: lemmas[word.text.lowercased()], at: Int32(position))
        }
    }

    func term(_ typed: UserText, beginning: Bool) -> AnalyzedTerm {
        guard let word = Self.words(of: typed.revealForDisplay()).first?.text else {
            return AnalyzedTerm(alternatives: [], parts: [])
        }
        let folded = Self.fold(word)
        let form = Self.lemmas(of: word)[word.lowercased()].map(Self.fold) ?? folded
        var alternatives = [TermAlternative(token: IndexToken(position: 0, mark: .word, text: folded), beginning: false, grade: .folded)]
        if word.lowercased() != folded {
            alternatives.append(TermAlternative(token: IndexToken(position: 0, mark: .accented, text: word.lowercased()), beginning: false, grade: .accented))
        }
        alternatives.append(TermAlternative(token: IndexToken(position: 0, mark: .form, text: folded), beginning: false, grade: .form))
        if form != folded, !form.isEmpty {
            alternatives.append(TermAlternative(token: IndexToken(position: 0, mark: .word, text: form), beginning: false, grade: .form))
            alternatives.append(TermAlternative(token: IndexToken(position: 0, mark: .form, text: form), beginning: false, grade: .form))
        }
        if beginning {
            alternatives.append(TermAlternative(token: IndexToken(position: 0, mark: .word, text: folded), beginning: true, grade: .beginning))
        }
        return AnalyzedTerm(alternatives: alternatives, parts: [])
    }

    func wordRanges(of text: UserText) -> [Range<Int>] {
        Self.words(of: text.revealForDisplay()).map(\.range)
    }

    /// One word of a text: its UTF-16 range and its letters.
    struct Word {
        /// The UTF-16 range.
        let range: Range<Int>
        /// The word as written.
        let text: String
    }

    /// The runs of letters and digits of `string` with their UTF-16 ranges.
    static func words(of string: String) -> [Word] {
        var words: [Word] = []
        var start: Int?
        var current = ""
        var offset = 0
        for character in string {
            if character.isLetter || character.isNumber {
                if start == nil {
                    start = offset
                }
                current.append(character)
            } else if let begun = start {
                words.append(Word(range: begun..<offset, text: current))
                start = nil
                current = ""
            }
            offset += character.utf16.count
        }
        if let begun = start {
            words.append(Word(range: begun..<offset, text: current))
        }
        return words
    }

    /// The tokens of one word at `position`.
    static func tokens(of word: String, form: String?, at position: Int32) -> [IndexToken] {
        let folded = fold(word)
        var tokens = [IndexToken(position: position, mark: .word, text: folded)]
        if word.lowercased() != folded {
            tokens.append(IndexToken(position: position, mark: .accented, text: word.lowercased()))
        }
        if let form = form.map(fold), form != folded, !form.isEmpty {
            tokens.append(IndexToken(position: position, mark: .form, text: form))
        }
        return tokens
    }

    /// The system tagger's lemma of each word of `string` (lower-cased word to lemma).
    static func lemmas(of string: String) -> [String: String] {
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = string
        var lemmas: [String: String] = [:]
        tagger.enumerateTags(in: string.startIndex..<string.endIndex, unit: .word, scheme: .lemma, options: [.omitPunctuation, .omitWhitespace]) {
            tag, range in
            if let tag {
                lemmas[String(string[range]).lowercased()] = tag.rawValue.lowercased()
            }
            return true
        }
        return lemmas
    }

    /// Case and accents folded.
    static func fold(_ word: String) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }
}

/// A store that vouches for every hit (the corpus has no account store).
struct AgreeingStore: SearchAuthority {
    func standing(of records: [SearchRecord]) throws(StoreFailure) -> AuthorityAnswer {
        AuthorityAnswer(standings: records.map { _ in .current }, reads: 0)
    }
}

/// The corpus's end as the receive clock.
struct FixedClock: SearchReceiveClock {
    /// The instant.
    let now: Int64

    func receiveLimit() -> ServerInstant { ServerInstant(milliseconds: now) }
}
