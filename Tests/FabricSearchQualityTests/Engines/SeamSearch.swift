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

/// Any engine behind the seam (`docs/research/search-spec-proposal.md#the-search-engine-contract`): the yardstick's questions asked through an
/// account's `AccountMessageSearch` and its pages (`MessageSearchPaging`), exactly as the window and the tool will ask
/// them, so the run that turns the switch measures the path a person's search takes, gate included.
///
/// Today's engine through the seam answers as `TodaysSearch` does (`SeamYardstickTests`), which proves the adapter.
/// The search file's engine comes through the same adapter once the wiring module links it: `make(corpus:engines:)`
/// with `MessageSearchEngines(choice: .searchFile, searchFile: wiring)` over a store built live or moved (section 5's
/// `.live` and `.moved`), and `structured` is then the query language's parse and resolution of the text.
final class SeamSearch: SearchEngineUnderTest {
    /// The account's message search.
    private let search: any AccountMessageSearch
    /// The corpus message of each event.
    private let messages: [EventId: MessageID]
    /// The text of each message, for today's marks.
    private let texts: [MessageID: String]
    /// The structured query of a typed text.
    private let structured: @Sendable (String) -> StructuredQuery
    /// Cursors handed out, by token.
    private let cursors = Mutex<[String: MessagePageCursor]>([:])
    /// The writer, released by `close`.
    private let writer: FencedWriter

    /// The engines `engines` choose over a store of `corpus` written as today's index holds it (`TodaysSearch`'s
    /// documents), the store in a new folder of the process's scratch folder.
    static func make(
        _ corpus: Corpus, engines: MessageSearchEngines, structured: @escaping @Sendable (String) -> StructuredQuery = { _ in StructuredQuery(requirements: []) }
    ) async throws -> SeamSearch {
        let store = try await TodaysIndexStore.make(corpus)
        let parts = AccountSearchParts(
            account: store.account, user: try UserId("@viewer:yardstick.test"), readers: store.readers, damage: QuietDamage())
        return SeamSearch(search: engines.account(parts), messages: store.messages, texts: store.texts, structured: structured, writer: store.writer)
    }

    /// A search through `search`.
    private init(
        search: any AccountMessageSearch, messages: [EventId: MessageID], texts: [MessageID: String], structured: @escaping @Sendable (String) -> StructuredQuery,
        writer: FencedWriter
    ) {
        self.search = search
        self.messages = messages
        self.texts = texts
        self.structured = structured
        self.writer = writer
    }

    /// One page, through a new view's pages (each question is its own search, as a person's next search is).
    func page(_ request: YardstickRequest) async throws -> YardstickPage {
        let after: MessagePageCursor?
        if let token = request.after {
            guard let cursor = cursors.withLock({ $0[token.token] }) else {
                throw TodaysSearchFailure.unknownCursor
            }
            after = cursor
        } else {
            after = nil
        }
        let sort: SearchSort =
            switch request.order {
            case .relevant: .relevance
            case .newest: .newest
            case .oldest: .oldest
            }
        let pageRequest = MessagePageRequest(
            typed: UserText(request.query), query: structured(request.query), sort: sort, scope: .account, visible: .everything, after: after,
            sequence: 1)
        guard case .page(let answer) = try await search.pager().page(pageRequest) else {
            throw TodaysSearchFailure.superseded
        }
        let hits = answer.hits.compactMap { hit -> YardstickHit? in
            guard let message = messages[hit.event] else {
                return nil
            }
            return YardstickHit(message: message, marks: marks(of: hit, message: message, query: request.query))
        }
        var next: YardstickCursor?
        if let cursor = answer.next {
            let token = YardstickCursor(token: UUID().uuidString)
            cursors.withLock { $0[token.token] = cursor }
            next = token
        }
        let work = CountedWork(
            examined: answer.work.matchesExamined, steps: answer.work.statementSteps, pageRequests: answer.work.pageRequests,
            matchesScored: answer.work.matchesExamined)
        return YardstickPage(hits: hits, next: next, work: work)
    }

    /// What a card marks: the engine's spans, or today's terms found again in the text.
    private func marks(of hit: MessagePageHit, message: MessageID, query: String) -> [MarkedRange] {
        switch hit.marks {
        case .spans(let spans): spans.map { MarkedRange(start: $0.range.lowerBound, length: $0.range.count) }.sorted()
        case .queryTerms, .serverHighlights: TodaysSearch.marks(in: texts[message] ?? "", query: query)
        }
    }

    /// Releases the store's writer.
    func close() async {
        await writer.release()
    }
}

/// A store of a corpus written as today's index holds it: the projection's own document and token rows, as
/// `TodaysSearch` writes them (one copy of its loader, so that file stays the yardstick author's).
struct TodaysIndexStore {
    /// The account.
    let account: AccountKey
    /// The readers.
    let readers: ReaderPool
    /// The writer.
    let writer: FencedWriter
    /// The corpus message of each event.
    let messages: [EventId: MessageID]
    /// The text of each message.
    let texts: [MessageID: String]

    /// The store of `corpus`.
    static func make(_ corpus: Corpus) async throws -> TodaysIndexStore {
        let root = try TestScratch.processFolder().appending(path: "seam-search-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let location = StoreLocation(root: FabricPaths(root: root), account: account)
        let modules = try SchemaModuleSet.accountStore([DataCoreModule.self, WorkModule.self, SyncModule.self, SearchModule.self])
        _ = try await StoreTemplates.createAccountStore(location, modules: modules, creator: .app)
        let keys = SeamKeys()
        let lease = try await FileLeaseAcquirer(modules: modules, build: BuildIdentity.buildNumber).acquire(location, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: location, lease: lease, registry: .empty, sealing: keys, feed: ChangeFeed(), checkpoints: .standard)
        let readers = try ReaderPool(store: location, connections: ReaderCount(2), profile: .host, sealing: keys)
        let limit = ServerInstant(milliseconds: corpus.now)
        let blind = BlindTokenizer(key: try await readers.read { snapshot throws(StoreFailure) in try snapshot.derivedKey(.searchIndex) }.value)
        var events: [EventId: MessageID] = [:]
        var texts: [MessageID: String] = [:]
        var rows: [(event: EventId, room: RoomId, key: SearchDocKey, text: String, tokens: String)] = []
        var ties: [Int64: Int64] = [:]
        for message in corpus.messages where !message.text.isEmpty {
            let event = try EventId("$\(message.id.raw)")
            let room = try RoomId("!c\(message.conversation.index):yardstick.test")
            let clamped = ClampedTimestamp(message.time, receivedBy: limit)
            let tie = ties[clamped.value, default: 0]
            ties[clamped.value] = tie + 1
            events[event] = message.id
            texts[message.id] = message.text
            rows.append(
                (event: event, room: room, key: SearchDocKey(milliseconds: clamped, tie: tie), text: message.text,
                 tokens: DocumentTokens.column(of: message.text, room: room, blind: blind)))
        }
        var start = 0
        while start < rows.count {
            let batch = Array(rows[start..<min(start + 5_000, rows.count)])
            try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
                for row in batch {
                    let roomNid = try txn.intern(row.room)
                    let event = try txn.intern(row.event, receivedIn: roomNid).nid
                    let sealed = try txn.seal(Array(row.text.utf8), column: SearchDocText.column, rowKey: SearchDocText.rowKey(event))
                    try txn.execute(DocumentWrite.insert, Parameters(row.key.rawValue, event, roomNid, [UInt8](), sealed, .message), effect: .bookkeeping)
                    try txn.execute(IndexRowWrite.insert, Parameters(row.key.rawValue, row.tokens), effect: .bookkeeping)
                }
            }.value
            start += 5_000
        }
        return TodaysIndexStore(account: account, readers: readers, writer: writer, messages: events, texts: texts)
    }

    /// The commit context of the writes: one never-advanced manual clock's reading.
    private static var context: CommitContext {
        let instant = ManualTimeSource().continuous.continuousInstant
        return CommitContext(attention: .none, now: instant, receivedAt: instant)
    }
}

/// A damage sink that keeps nothing.
private struct QuietDamage: SearchDamageSink {
    /// Nothing.
    func damaged(_ target: SearchRebuildTarget) async {}
}

/// The sealing key of the seam's yardstick stores: SHA-256 of a constant.
private final class SeamKeys: SealingKeyProvider {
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
