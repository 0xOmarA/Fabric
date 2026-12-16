import CryptoKit
import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestSearchQuality
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

@testable import FabricSearch

/// The search on `develop` behind the yardstick's protocol: the store's real message index (`search_doc` with sealed
/// text, `search_fts` with the blind tokens and the room token, as the projection writes them, DC 14.3) and the real
/// `SearchSession` paging through it. The query text goes in as typed; today's search has no modifiers, no sorts
/// (it lists newest first under every sort) and marks what the results row marks (`SearchMarking` of FabricUI, through
/// `SearchSuggestionRules.matchedRanges`: every whitespace-separated piece of the query found case- and
/// accent-insensitively; `TodaysSearch.marks` repeats that rule, which lives in a main-actor module this target does not
/// link).
///
/// Documents are written directly, as `SeededIndex` of FabricSearchTests writes its full documents: the projection's
/// own rows, without the timeline and relations tables it reads them from. A deleted message has no document.
final class TodaysSearch: SearchEngineUnderTest {
    /// The receive limit every key is clamped to: the corpus's end.
    private let receiveLimit: ServerInstant
    /// The readers of the store (`SeamSearch` reads the same store through the seam).
    let readers: ReaderPool
    /// The writer, released by `close`.
    private let writer: FencedWriter
    /// The corpus message of each event.
    let messages: [EventId: MessageID]
    /// The text of each message.
    let texts: [MessageID: String]
    /// Cursors handed out, by token.
    private let cursors = Mutex<[String: SearchCursor]>([:])

    /// Today's search over `corpus`, its store in a new folder of the process's scratch folder (the engine outlives the
    /// test that builds it: every test of the process reuses one run).
    static func make(_ corpus: Corpus) async throws -> TodaysSearch {
        let root = try TestScratch.processFolder().appending(path: "todays-search-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let location = StoreLocation(root: FabricPaths(root: root), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let modules = try SchemaModuleSet.accountStore([DataCoreModule.self, WorkModule.self, SyncModule.self, SearchModule.self])
        _ = try await StoreTemplates.createAccountStore(location, modules: modules, creator: .app)
        let keys = YardstickKeys()
        let lease = try await FileLeaseAcquirer(modules: modules, build: BuildIdentity.buildNumber).acquire(location, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: location, lease: lease, registry: .empty, sealing: keys, feed: ChangeFeed(), checkpoints: .standard)
        let readers = try ReaderPool(store: location, connections: ReaderCount(2), profile: .host, sealing: keys)
        let limit = ServerInstant(milliseconds: corpus.now)
        let blind = BlindTokenizer(key: try await readers.read { snapshot throws(StoreFailure) in try snapshot.derivedKey(.searchIndex) }.value)
        var events: [EventId: MessageID] = [:]
        var texts: [MessageID: String] = [:]
        var rows: [Row] = []
        var ties: [Int64: Int64] = [:]
        for message in corpus.messages where !message.text.isEmpty && message.availability == .onThisMac {
            let event = try EventId("$\(message.id.raw)")
            let room = try RoomId("!c\(message.conversation.index):yardstick.test")
            let clamped = ClampedTimestamp(message.time, receivedBy: limit)
            let tie = ties[clamped.value, default: 0]
            ties[clamped.value] = tie + 1
            events[event] = message.id
            texts[message.id] = message.text
            rows.append(
                Row(event: event, room: room, key: SearchDocKey(milliseconds: clamped, tie: tie), text: message.text,
                    tokens: DocumentTokens.column(of: message.text, room: room, blind: blind)))
        }
        var start = 0
        while start < rows.count {
            let batch = Array(rows[start..<min(start + 5_000, rows.count)])
            try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
                for row in batch {
                    let roomNid = try txn.intern(row.room)
                    let event = try txn.intern(row.event, receivedIn: roomNid).nid
                    let sealed = try txn.seal(Array(row.text.utf8), column: SearchDocText.column, rowKey: SearchDocText.rowKey(event))
                    try txn.execute(SearchTableSQL.insertDocument, Parameters(row.key.rawValue, event, roomNid, [UInt8](), sealed, .message), effect: .bookkeeping)
                    try txn.execute(SearchTableSQL.insertIndexRow, Parameters(row.key.rawValue, row.tokens), effect: .bookkeeping)
                }
            }.value
            start += 5_000
        }
        let coverage = Self.coverageRows(corpus)
        try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            for row in coverage {
                let roomNid = try txn.intern(row.room)
                try txn.execute(
                    SearchCoverageSQL.upsert, Parameters(roomNid, row.indexed, Int64(0), row.undecryptable, Int64(0), row.reach, Int64(0)),
                    effect: .bookkeeping)
            }
        }.value
        return TodaysSearch(receiveLimit: limit, readers: readers, writer: writer, messages: events, texts: texts)
    }

    /// A search over a written store.
    private init(receiveLimit: ServerInstant, readers: ReaderPool, writer: FencedWriter, messages: [EventId: MessageID], texts: [MessageID: String]) {
        self.receiveLimit = receiveLimit
        self.readers = readers
        self.writer = writer
        self.messages = messages
        self.texts = texts
    }

    /// One page, newest first whatever the order asked.
    func page(_ request: YardstickRequest) async throws -> YardstickPage {
        let session = SearchSession(readers: readers, damage: IgnoredDamage())
        let query = SearchQuery(text: UserText(request.query), scope: .account, sequence: 1)
        let outcome: SearchOutcome
        if let token = request.after {
            guard let cursor = cursors.withLock({ $0[token.token] }) else {
                throw TodaysSearchFailure.unknownCursor
            }
            outcome = try await session.nextPage(query, after: cursor)
        } else {
            outcome = try await session.firstPage(query)
        }
        guard case .page(let page) = outcome else {
            throw TodaysSearchFailure.superseded
        }
        let hits = page.hits.compactMap { hit -> YardstickHit? in
            guard let message = messages[hit.event] else { return nil }
            return YardstickHit(message: message, marks: Self.marks(in: texts[message] ?? "", query: request.query))
        }
        var next: YardstickCursor?
        if case .more(let cursor) = page.continuation {
            let token = YardstickCursor(token: UUID().uuidString)
            cursors.withLock { $0[token.token] = cursor }
            next = token
        }
        let coverage = page.coverage.compactMap { room, cover -> YardstickCoverage? in
            guard cover.history == .gapsRemain || cover.waitingForKeys > 0, let id = Self.conversation(of: room) else { return nil }
            return YardstickCoverage(conversation: id, searchedBackTo: nil, waitingForKeys: cover.waitingForKeys, neverReadable: 0)
        }.sorted { $0.conversation < $1.conversation }
        return YardstickPage(
            hits: hits, next: next, work: CountedWork(examined: page.work.candidatesExamined, steps: page.work.statementSteps), coverage: coverage)
    }

    /// Each conversation's coverage row as the index job keeps it (DC 14): documents held, messages that cannot be read
    /// yet (waiting for keys and never readable together: today's store does not tell them apart), and whether its
    /// history reaches the start.
    private static func coverageRows(_ corpus: Corpus) -> [(room: RoomId, indexed: Int64, undecryptable: Int64, reach: HistoryReach)] {
        corpus.conversations.compactMap { conversation in
            guard let room = try? RoomId("!c\(conversation.id.index):yardstick.test") else { return nil }
            let messages = corpus.messages.filter { $0.conversation == conversation.id }
            let indexed = Int64(messages.filter { $0.availability == .onThisMac && !$0.text.isEmpty }.count)
            let unreadable = Int64(messages.filter { $0.availability == .waitingForKeys || $0.availability == .neverReadable }.count)
            let gaps = messages.contains { $0.availability == .notDownloaded }
            return (room, indexed, unreadable, gaps ? .gapsRemain : .reachesRoomStart)
        }
    }

    /// The conversation of one of the yardstick's rooms (`!c<index>:yardstick.test`).
    static func conversation(of room: RoomId) -> ConversationID? {
        let raw = room.rawValue
        guard raw.hasPrefix("!c"), let colon = raw.firstIndex(of: ":"), let index = Int(raw[raw.index(raw.startIndex, offsetBy: 2)..<colon]) else {
            return nil
        }
        return ConversationID(index)
    }

    /// Releases the store's writer.
    func close() async {
        await writer.release()
    }

    /// What today's results row marks in `text` for `query`: every occurrence of each whitespace-separated piece of
    /// the query, case- and accent-insensitively, as `SearchSuggestionRules.matchedRanges` finds them, in UTF-16 units.
    static func marks(in text: String, query: String) -> [MarkedRange] {
        var ranges: [MarkedRange] = []
        for term in query.split(whereSeparator: \.isWhitespace) where !term.isEmpty {
            var start = text.startIndex
            while start < text.endIndex,
                let found = text.range(of: String(term), options: [.caseInsensitive, .diacriticInsensitive], range: start..<text.endIndex)
            {
                let offset = text.utf16.distance(from: text.utf16.startIndex, to: found.lowerBound)
                ranges.append(MarkedRange(start: offset, length: text.utf16.distance(from: found.lowerBound, to: found.upperBound)))
                start = found.upperBound
            }
        }
        return ranges.sorted()
    }

    /// The commit context of the writes: one never-advanced manual clock's reading.
    private static var context: CommitContext {
        let instant = ManualTimeSource().continuous.continuousInstant
        return CommitContext(attention: .none, now: instant, receivedAt: instant)
    }

    /// One document to write.
    private struct Row: Sendable {
        let event: EventId
        let room: RoomId
        let key: SearchDocKey
        let text: String
        let tokens: String
    }
}

/// Why today's search could not answer.
enum TodaysSearchFailure: Error {
    /// A newer query replaced this one (never, with one session per page).
    case superseded
    /// The cursor was not handed out by this engine.
    case unknownCursor
}

/// A damage sink that keeps nothing: the yardstick's store is never damaged on purpose.
private struct IgnoredDamage: SearchDamageSink {
    /// Nothing.
    func damaged(_ target: SearchRebuildTarget) async {}
}

/// The sealing key of the yardstick's stores: SHA-256 of a constant.
private final class YardstickKeys: SealingKeyProvider {
    /// The key.
    private let key: SealingKey?

    /// The constant key.
    init() {
        key = try? SealingKey(SecretBytes(Array(SHA256.hash(data: Data("fabric search yardstick".utf8)))))
    }

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        key.map(SealingKeyRead.available) ?? .unavailable(.locked)
    }
}
