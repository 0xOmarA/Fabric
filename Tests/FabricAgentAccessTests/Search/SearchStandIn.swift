import FabricAccount
import FabricCore
import FabricJSON
import FabricMCP
import FabricSearch
import FabricStore
import Foundation
import Synchronization

@testable import FabricAgentAccess
@testable import FabricSync

/// How far back this Mac holds a stand-in conversation.
enum StandInReach: Sendable {
    /// All of it.
    case complete
    /// Back to a date.
    case partial
    /// Back to a date, and only what sync brought (spec C4).
    case notDownloaded
    /// Nothing above its newest hole.
    case nothing

    /// The reach as `SearchedHistory` gives it.
    var searched: SearchedHistory {
        switch self {
        case .complete: .all(.roomStart)
        case .partial: .back(to: ServerInstant(milliseconds: 1_700_000_000_000))
        case .notDownloaded: .notDownloaded(back: ServerInstant(milliseconds: 1_700_000_000_000))
        case .nothing: .nothing
        }
    }
}

/// One conversation of the stand-in world.
struct StandInRoom: Sendable {
    /// The room.
    let id: RoomId
    /// Its name.
    let name: String
    /// Whether it is encrypted.
    let encrypted: Bool
    /// How much of its history this Mac holds.
    let history: StandInReach
    /// Messages never readable.
    let unreadable: Int
    /// Messages waiting for keys.
    let waitingForKeys: Int

    /// A room, complete and readable unless said otherwise.
    init(_ id: RoomId, _ name: String, encrypted: Bool = false, history: StandInReach = .complete, unreadable: Int = 0, waitingForKeys: Int = 0) {
        self.id = id
        self.name = name
        self.encrypted = encrypted
        self.history = history
        self.unreadable = unreadable
        self.waitingForKeys = waitingForKeys
    }

    /// Whether search of it is not complete.
    var incomplete: Bool {
        history != .complete || unreadable > 0 || waitingForKeys > 0
    }
}

/// One message of the stand-in world, in arrival order (its index is its document key).
struct StandInMessage: Sendable {
    /// The event.
    let event: EventId
    /// Its room.
    let room: RoomId
    /// Its sender.
    let sender: UserId
    /// Its text.
    let text: String
    /// Its thread.
    let thread: EventId?
    /// When it was sent, in milliseconds since 1970.
    let at: Int64
    /// What the store holds of it now; the index keeps `text` whatever happened since.
    var stored: StoredMessage = .asIndexed
}

/// What the store holds of a message the index still has.
enum StoredMessage: Sendable {
    /// The text the index has.
    case asIndexed
    /// A deletion: the message is redacted.
    case deleted
    /// An edit the index has not caught up with.
    case replaced(String)
    /// Nothing: the store evicted it, and search keeps its text until a redaction removes it.
    case evicted
}

/// What the tool asked the stand-in, in order.
struct StandInLog: Sendable {
    /// The rooms of each server search.
    var serverAsks: [[RoomId]] = []
    /// The events whose context was read.
    var contexts: [EventId] = []
    /// The events whose messages were read.
    var messagesRead: [EventId] = []
    /// The page requests.
    var pages: [MessagePageRequest] = []
    /// The people whose profile was asked of a server.
    var profileReads: [UserId] = []
    /// The words of each corrections ask.
    var correctionsAsked: [[String]] = []
}

/// The search seam's engine, the coverage, directories, message assembly and server search behind
/// `MessageSearchSource`, over a small fixed world (agent access 15.17's tests). An honest stand-in applies the
/// visibility each request carries, as both engines do; a leaky one ignores it and shows the grant's hidden
/// conversations as shown, so a test shows the tool's own check of every room it names holds even when a read below it
/// returns a hidden room. Matching is whole words without case; the order is newest first unless the engine ranks.
final class StandInSearch: MessageSearchSource, MessageSearchPaging, AccountReadSource {
    /// The account's user.
    let me: UserId
    /// The people the directories know.
    let people: [ResolvedPerson]
    /// The conversations.
    let rooms: [StandInRoom]
    /// Whether the reads ignore the grant's filter.
    let leaky: Bool
    /// Whether the account is a guest.
    let guest: Bool
    /// What the server answers.
    let serverAnswer: ServerSearchAnswer
    /// The present for date reading.
    let now: Date
    /// Whether the engine ranks and honours Oldest; one that does not answers newest first whatever was asked, as
    /// today's index does.
    let ranks: Bool
    /// Whether the engine counts.
    let counts: Bool
    /// The corrections the index offers, by the word typed (lower case).
    let corrections: [String: String]
    /// A clause the engine cannot run, when the test makes it refuse.
    let refuses: SearchUnsupported?
    /// The messages, the index's generation, and the log.
    private let state: Mutex<(messages: [StandInMessage], generation: Int64, log: StandInLog)>

    /// A world.
    init(
        me: UserId, people: [ResolvedPerson], rooms: [StandInRoom], messages: [StandInMessage], leaky: Bool = false, guest: Bool = false,
        serverAnswer: ServerSearchAnswer = .searched, now: Date = Date(timeIntervalSince1970: 1_790_000_000), ranks: Bool = true, counts: Bool = true,
        corrections: [String: String] = [:], refuses: SearchUnsupported? = nil
    ) {
        self.me = me
        self.people = people
        self.rooms = rooms
        self.leaky = leaky
        self.guest = guest
        self.serverAnswer = serverAnswer
        self.now = now
        self.ranks = ranks
        self.counts = counts
        self.corrections = corrections
        self.refuses = refuses
        state = Mutex((messages, 1, StandInLog()))
    }

    /// What the tool asked so far.
    var log: StandInLog {
        state.withLock { $0.log }
    }

    /// A message arrives.
    func arrive(_ message: StandInMessage) {
        state.withLock { $0.messages.append(message) }
    }

    /// The index is rebuilt: every older cursor is gone.
    func rebuild() {
        state.withLock { $0.generation += 1 }
    }

    // MARK: Visibility

    /// Whether `filter` shows `room`.
    private func shows(_ room: StandInRoom, under filter: GrantRoomFilter) -> Bool {
        switch filter {
        case .everyRoom: true
        case .unencryptedOnly: !room.encrypted
        }
    }

    /// Whether a request that carries `visible` reads `room`: always for a leaky stand-in.
    private func reads(_ room: RoomId, visible: SearchVisibility) -> Bool {
        guard rooms.contains(where: { $0.id == room }) else {
            return false
        }
        switch visible {
        case .everything: return true
        case .only(let shown): return leaky || shown.contains(room)
        }
    }

    // MARK: MessageSearchSource

    /// The fixed present in UTC.
    func dates() async -> QueryDateContext {
        QueryDateContext(now: now, timeZone: .gmt)
    }

    /// The directories over the conversations shown, which a leaky stand-in's are all of them.
    func resolver(conversations: SearchConversations) -> any SearchValueResolver {
        StandInDirectory(me: me, people: people, rooms: rooms.filter { conversations.shown[$0.id] != nil })
    }

    /// The conversations, split by the grant; a leaky stand-in shows every one.
    func conversations(rooms filter: GrantRoomFilter) async throws(MessageSearchFailure) -> SearchConversations {
        var shown: [RoomId: ConversationFacts] = [:]
        var hidden = Set<RoomId>()
        for room in rooms {
            if leaky || shows(room, under: filter) {
                shown[room.id] = ConversationFacts(name: UserText(room.name), encrypted: room.encrypted, via: [], reach: room.history.searched)
            } else {
                hidden.insert(room.id)
            }
        }
        return SearchConversations(shown: shown, hidden: leaky ? [] : hidden)
    }

    /// This world as the seam's pager.
    func pager() -> any MessageSearchPaging {
        self
    }

    /// Matches in the request's moment, after its cursor, in the order the engine gives.
    func page(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageOutcome {
        let (messages, generation) = state.withLock { state in
            state.log.pages.append(request)
            return (state.messages, state.generation)
        }
        if let refuses {
            throw .unsupported(refuses)
        }
        var mark = Int64(messages.count - 1)
        var after: Int?
        if let cursor = request.after {
            guard cursor.snapshot.file == Self.file(generation), cursor.token.count == 8 else {
                throw .cursorExpired
            }
            mark = cursor.snapshot.mark
            after = Int(Self.number(cursor.token))
        }
        let order: SearchSort = ranks ? request.sort : .newest
        var matching = messages.enumerated().filter { index, message in
            Int64(index) <= mark && reads(message.room, visible: request.visible) && StandInMatching.matches(message, request.query)
                && Self.inScope(message.room, request.scope)
        }
        if order != .oldest {
            matching.reverse()
        }
        var start = 0
        if let after, let at = matching.firstIndex(where: { $0.offset == after }) {
            start = at + 1
        }
        let slice = Array(matching.dropFirst(start).prefix(request.pageSize))
        let moment = MessagePageMoment(file: Self.file(generation), mark: mark)
        let more = start + slice.count < matching.count
        let next = more ? slice.last.map { MessagePageCursor(engine: .blindIndex, snapshot: moment, token: Self.token(Int64($0.offset))) } : nil
        let hits = slice.map { index, message in
            MessagePageHit(
                event: message.event, room: message.room, sender: message.sender, threadRoot: message.thread, kinds: [], text: UserText(message.text),
                key: SearchDocKey(rawValue: (message.at << 16) | Int64(index)), score: nil,
                marks: .spans(StandInMatching.ranges(message.text, request.query).map { MatchSpan(range: $0, grade: .beginning) }),
                standing: MessageHitStanding(conversation: .joined, event: Self.evicted(message) ? .evicted : .held))
        }
        let inScope = rooms.filter { Self.inScope($0.id, request.scope) && reads($0.id, visible: request.visible) }
        let coverage = SearchCoverageReport(
            searched: inScope.count,
            incomplete: inScope.filter(\.incomplete).map { room in
                SearchConversationCoverage(
                    room: room.id, history: room.history == .complete ? .reachesRoomStart : .gapsRemain, searchedBack: room.history.searched,
                    waitingForKeys: room.waitingForKeys, queued: 0, unreadable: room.unreadable, cut: 0)
            }, preparing: nil)
        return .page(
            MessagePageAnswer(
                answeredBy: .blindIndex, sort: order, hits: hits, next: next, snapshot: moment, ranked: .everyMatch, coverage: coverage, withheld: 0,
                work: MessagePageWork(statementSteps: 0, pageRequests: 0, matchesExamined: slice.count)))
    }

    /// How many messages match, when the engine counts.
    func counts(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageCounts? {
        guard counts else {
            return nil
        }
        let messages = state.withLock { $0.messages }
        let mark = request.after?.snapshot.mark ?? Int64(messages.count - 1)
        let total = messages.enumerated().filter { index, message in
            Int64(index) <= mark && reads(message.room, visible: request.visible) && StandInMatching.matches(message, request.query)
                && Self.inScope(message.room, request.scope)
        }.count
        return MessagePageCounts(conversations: [:], senders: [:], total: min(total, 1_000), exact: total <= 1_000)
    }

    /// The words of `words` the corrections know, each with its correction; every call is logged.
    func corrections(of words: [String], visible: SearchVisibility) async -> [WordCorrection] {
        state.withLock { $0.log.correctionsAsked.append(words) }
        return words.compactMap { typed in corrections[typed.lowercased()].map { WordCorrection(from: typed, to: $0) } }
    }

    /// The messages `events` of `room` as the store holds them now.
    func messages(_ events: [EventId], in room: VisibleRoom) async throws(MessageSearchFailure) -> [ConversationMessage] {
        let messages = state.withLock { state in
            state.log.messagesRead += events
            return state.messages
        }
        return messages.enumerated().filter { events.contains($0.element.event) && $0.element.room == room.id }.compactMap {
            Self.message($0.element, index: $0.offset)
        }
    }

    /// The messages before and after `event` in its room, or in its thread.
    func context(of event: EventId, thread: EventId?, in room: VisibleRoom, count: Int) async throws(MessageSearchFailure) -> SearchContext {
        let messages = state.withLock { state in
            state.log.contexts.append(event)
            return state.messages
        }
        let line = messages.enumerated().filter { $0.element.room == room.id && $0.element.thread == thread }
        guard let at = line.firstIndex(where: { $0.element.event == event }) else {
            return SearchContext(before: [], after: [])
        }
        let before = line[max(0, at - count)..<at].compactMap { Self.message($0.element, index: $0.offset) }
        let after = line[(at + 1)..<min(line.count, at + 1 + count)].compactMap { Self.message($0.element, index: $0.offset) }
        return SearchContext(before: before, after: after)
    }

    /// Records the ask and answers as set.
    func searchServer(_ query: StructuredQuery, rooms asked: [RoomId]) async -> ServerSearchAnswer {
        state.withLock { $0.log.serverAsks.append(asked) }
        return serverAnswer
    }

    // MARK: AccountReadSource

    /// No store.
    func scope(under grant: AccessGrant) async throws(ToolError) -> AccountReadScope {
        throw .internalFault(FaultReference.logged("the search stand-in has no store"))
    }

    /// A room ID the grant shows; aliases are unknown.
    func visibleRoom(_ reference: ConversationRef, in memberships: Set<FabricAgentAccess.OwnMembership>, under grant: AccessGrant) async throws(ToolError)
        -> VisibleRoom
    {
        guard case .room(let id) = reference, let room = rooms.first(where: { $0.id == id }), shows(room, under: grant.rooms) else {
            throw .conversationNotFound
        }
        return VisibleRoom(resolvedByGrant: id)
    }

    /// No event lookup.
    func visibleRoom(ofEvent event: EventId, under grant: AccessGrant) async throws(ToolError) -> VisibleRoom {
        throw .eventNotFound
    }

    /// No directory.
    func directory(under grant: AccessGrant) async throws(ToolError) -> DirectoryReads {
        throw .internalFault(FaultReference.logged("the search stand-in has no directory"))
    }

    /// A member's or a guest's standing.
    func standing(under grant: AccessGrant) async -> AccountStanding? {
        AccountStanding(state: .ready, kind: guest ? .guest : .member, device: nil, capabilities: guest ? AccessWorld.guest : AccessWorld.member())
    }

    /// No alias.
    func resolve(_ alias: RoomAlias, under grant: AccessGrant) async throws(ToolError) -> ResolvedAlias {
        throw .conversationNotFound
    }

    /// Found for a known person, not found otherwise; each read recorded, as a server would see it.
    func profile(of person: UserId, under grant: AccessGrant) async throws(ToolError) -> ProfileLookup {
        state.withLock { $0.log.profileReads.append(person) }
        return people.contains { $0.userID == person } || person == me ? .found(nil) : .notFound
    }

    /// Never waits.
    func awaitsOwner(under grant: AccessGrant) async -> Bool {
        false
    }

    /// This world.
    func messageSearch(under grant: AccessGrant) async throws(ToolError) -> any MessageSearchSource {
        self
    }

    // MARK: Helpers

    /// Whether `scope` keeps `room`.
    static func inScope(_ room: RoomId, _ scope: SearchScope) -> Bool {
        switch scope {
        case .account: true
        case .rooms(let rooms): rooms.rooms.contains(room)
        }
    }

    /// Whether the store evicted `message`.
    static func evicted(_ message: StandInMessage) -> Bool {
        if case .evicted = message.stored {
            return true
        }
        return false
    }

    /// The moment's file bytes of `generation`.
    static func file(_ generation: Int64) -> [UInt8] {
        token(generation)
    }

    /// Eight big-endian bytes of `number`.
    static func token(_ number: Int64) -> [UInt8] {
        (0..<8).reversed().map { UInt8(truncatingIfNeeded: UInt64(bitPattern: number) >> ($0 * 8)) }
    }

    /// The number eight big-endian bytes hold.
    static func number(_ bytes: [UInt8]) -> Int64 {
        Int64(bitPattern: bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
    }

    /// `message` as the timeline assembles it; none for one the store evicted.
    static func message(_ message: StandInMessage, index: Int) -> ConversationMessage? {
        guard let sequence = try? SequenceID(Int64(index + 1)) else {
            return nil
        }
        let cursor = WindowCursor(sequence: sequence, order: OrderKey(major: Int64(index)))
        let kind: MessageKindValue
        let text: UserText?
        switch message.stored {
        case .asIndexed: (kind, text) = (.text, UserText(message.text))
        case .deleted: (kind, text) = (.deleted, nil)
        case .replaced(let edited): (kind, text) = (.text, UserText(edited))
        case .evicted: return nil
        }
        return ConversationMessage(
            cursor: cursor, id: message.event, sender: message.sender, at: ServerInstant(milliseconds: message.at), kind: kind,
            text: text, replyTo: nil, threadRoot: message.thread, threadReplies: nil, edited: false, reactions: [], mentionsYou: false,
            decryption: nil, media: nil)
    }
}

/// The stand-in's matching: every positive word or phrase as whole words without case, no excluded one, and the
/// filters it knows (conversation, sender, time, thread); other filters keep everything.
enum StandInMatching {
    /// Whether `message` meets `query`.
    static func matches(_ message: StandInMessage, _ query: StructuredQuery) -> Bool {
        query.requirements.allSatisfy { requirement in
            requirement.anyOf.contains { condition in
                holds(condition.test, message) != condition.excluded
            }
        }
    }

    /// Whether `test` holds for `message`.
    static func holds(_ test: QueryTest, _ message: StandInMessage) -> Bool {
        switch test {
        case .term(let typed, _): words(message.text).contains(typed.lowercased())
        case .phrase(let phrase): message.text.lowercased().contains(phrase.lowercased())
        case .sender(let user): message.sender == user
        case .conversation(let rooms): rooms.contains(message.room)
        case .time(let notBefore, let before): (notBefore.map { message.at >= $0 } ?? true) && (before.map { message.at < $0 } ?? true)
        case .inThread: message.thread != nil
        case .with, .mentions, .has, .reaction, .inDirectConversation, .fileType: true
        }
    }

    /// The UTF-16 ranges of the query's words in `text`.
    static func ranges(_ text: String, _ query: StructuredQuery) -> [Range<Int>] {
        let wanted = Set(
            query.requirements.flatMap(\.anyOf).compactMap { condition -> String? in
                guard !condition.excluded, case .term(let typed, _) = condition.test else {
                    return nil
                }
                return typed.lowercased()
            })
        var found: [Range<Int>] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { word, range, _, _ in
            guard let word, wanted.contains(word.lowercased()) else {
                return
            }
            let start = text.utf16.distance(from: text.utf16.startIndex, to: range.lowerBound)
            found.append(start..<(start + word.utf16.count))
        }
        return found
    }

    /// The lower-case words of `text`.
    static func words(_ text: String) -> Set<String> {
        var words = Set<String>()
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { word, _, _, _ in
            if let word {
                words.insert(word.lowercased())
            }
        }
        return words
    }
}

/// The stand-in's people and conversation directory: exact names without case.
struct StandInDirectory: SearchValueResolver {
    /// The account's user.
    let me: UserId
    /// The people.
    let people: [ResolvedPerson]
    /// The conversations it may name.
    let rooms: [StandInRoom]

    /// People by ID, local part or name.
    func resolve(person value: PersonValue) async -> PersonResolution {
        let found: [ResolvedPerson]
        switch value {
        case .me: return .person(ResolvedPerson(userID: me, displayName: "Me"))
        case .userID(let id): found = people.filter { $0.userID.rawValue == id }
        case .localpart(let local): found = people.filter { $0.userID.rawValue.hasPrefix("@" + local + ":") }
        case .name(let name): found = people.filter { $0.displayName.lowercased() == name.lowercased() }
        }
        switch found.count {
        case 0: return .notFound
        case 1: return .person(found[0])
        default: return .ambiguous(found)
        }
    }

    /// Conversations by ID or name.
    func resolve(conversation value: ConversationValue) async -> ConversationResolution {
        let found: [StandInRoom]
        switch value {
        case .roomID(let id): found = rooms.filter { $0.id.rawValue == id }
        case .name(let name): found = rooms.filter { $0.name.lowercased() == name.lowercased() }
        case .alias, .direct: found = []
        }
        let resolved = found.map { ResolvedConversation(roomID: $0.id, name: $0.name) }
        switch resolved.count {
        case 0: return .notFound
        case 1: return .conversations(resolved)
        default: return .ambiguous(resolved)
        }
    }
}
