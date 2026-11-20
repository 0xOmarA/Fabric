import FabricCore
import FabricSearch
import FabricSearchEngine
import FabricSearchWiring
import FabricStore
import FabricTestSearchQuality
import Foundation
import Synchronization

/// The shipped search-file pager after the real writer moves a synthetic account's stored events.
final class ShippedSearch: SearchEngineUnderTest {
    private let store: CorpusEventStore
    private let pager: any MessageSearchPaging
    private let directory: CorpusDirectory
    private let dates: QueryDateContext
    private let cursors = Mutex<[String: MessagePageCursor]>([:])
    private let recordedGaps = Mutex<[String: String]>([:])

    private let recordedFirstTexts = Mutex<[String: [MessageID: String]]>([:])

    var gaps: [String: String] { recordedGaps.withLock { $0 } }

    /// The first page's text as the reader returned it.
    func firstTexts(for query: String) -> [MessageID: String] {
        recordedFirstTexts.withLock { $0[query] ?? [:] }
    }

    static func make(_ corpus: Corpus) async throws -> ShippedSearch {
        let store = try await CorpusEventStore.make(corpus, includeSearchFile: true)
        do {
            let engines = SearchFileEngines(now: { corpus.now })
            let handle = try await open(store)
            let me = try UserId(corpus.viewer.userID)
            try await move(store, into: handle, me: me, now: corpus.now)
            let parts = AccountSearchParts(account: store.account, user: me, readers: store.readers, damage: ShippedSearchDamage(), searchFile: { handle })
            let search = MessageSearchEngines(choice: .shipped, searchFile: engines).account(parts)
            guard await search.answering(.account, visible: .everything) == .searchFile else {
                throw ShippedSearchFailure.fellBack
            }
            return ShippedSearch(store: store, pager: search.pager(), corpus: corpus)
        } catch {
            await store.writer.release()
            throw error
        }
    }

    private init(store: CorpusEventStore, pager: any MessageSearchPaging, corpus: Corpus) {
        self.store = store
        self.pager = pager
        directory = CorpusDirectory(corpus, rooms: store.rooms)
        dates = QueryDateContext(
            now: Date(timeIntervalSince1970: Double(corpus.now) / 1_000), timeZone: TimeZone(identifier: corpus.clock.timeZone) ?? .gmt)
    }

    func close() async {
        await store.writer.release()
    }

    func page(_ request: YardstickRequest) async throws -> YardstickPage {
        let resolved = await SearchQueryParser.parse(request.query, dates: dates).resolved(by: directory)
        guard let structured = resolved.structured, !structured.isEmpty else {
            return gap("query did not resolve to a searchable clause", for: request)
        }
        let sort: SearchSort =
            switch request.order {
            case .relevant: .relevance
            case .newest: .newest
            case .oldest: .oldest
            }
        let after: MessagePageCursor?
        if let token = request.after {
            guard let cursor = cursors.withLock({ $0[token.token] }) else {
                throw ShippedSearchFailure.missingCursor
            }
            after = cursor
        } else {
            after = nil
        }
        let page = MessagePageRequest(
            typed: UserText(request.query), query: structured, sort: sort, scope: .account, visible: .everything, after: after, sequence: 1)
        let answer: MessagePageAnswer
        do {
            guard case .page(let value) = try await pager.page(page), value.answeredBy == .searchFile else {
                throw ShippedSearchFailure.fellBack
            }
            answer = value
        } catch SearchFailure.unsupported(let reason) {
            return gap("unsupported: \(reason)", for: request)
        }
        let hits = try answer.hits.map { hit in
            guard let id = store.messages[hit.event] else {
                throw ShippedSearchFailure.unexpectedEvent(hit.event)
            }
            guard case .spans(let spans) = hit.marks else {
                throw ShippedSearchFailure.unexpectedMarks
            }
            return YardstickHit(message: id, marks: spans.map { MarkedRange(start: $0.range.lowerBound, length: $0.range.count) })
        }
        if request.after == nil, request.order == .relevant {
            let texts = Dictionary(zip(hits.map(\.message), answer.hits.map { $0.text.revealForDisplay() }), uniquingKeysWith: { first, _ in first })
            recordedFirstTexts.withLock { if $0[request.query] == nil { $0[request.query] = texts } }
        }
        let next = answer.next.map { cursor in
            let token = YardstickCursor(token: UUID().uuidString)
            cursors.withLock { $0[token.token] = cursor }
            return token
        }
        return YardstickPage(
            hits: hits, next: next,
            work: CountedWork(
                examined: answer.work.matchesExamined, steps: answer.work.statementSteps, pageRequests: answer.work.pageRequests,
                matchesScored: answer.work.matchesExamined))
    }

    private func gap(_ reason: String, for request: YardstickRequest) -> YardstickPage {
        recordedGaps.withLock { $0[request.query] = reason }
        return YardstickPage(hits: [], next: nil, work: .none)
    }

    private static func open(_ store: CorpusEventStore) async throws -> SearchFileHandle {
        let census = ResourceCensus.standalone()
        let writer = store.writer
        let opened = try await SearchFileOpening.open(paths: store.location.paths, state: store) { attachment throws(StoreFailure) in
            try writer.searchConnection(attachment, profile: .host, census: census)
        }
        let readers = try ReaderPool(
            store: store.location, connections: ReaderCount(1), profile: .host, sealing: CorpusStoreKeys(), searchFile: opened.attachment)
        let file = SearchFileHandle.File(attachment: opened.attachment, identity: opened.identity, readers: readers)
        return SearchFileHandle(
            file: file,
            connect: { attachment, checkpoint throws(StoreFailure) in
                try writer.searchFileConnection(attachment, profile: .host, census: census, onSearchCheckpoint: checkpoint)
            },
            renew: { _ in throw StoreFailure.corrupt })
    }

    private static func move(_ store: CorpusEventStore, into handle: SearchFileHandle, me: UserId, now: Int64) async throws {
        let connection = try handle.writerConnection()
        do {
            let live = SearchFileWriterParts().liveIndex(
                readers: store.readers, file: connection, ownUser: me, plaintext: ShippedSearchPlaintext(), analyzer: SearchAnalyzer(forms: SystemWordForms()),
                clock: ShippedSearchClock(now: now))
            _ = try await live.recover()
            let writer = SearchFileMoveWriter(live: live, readers: handle.file.readers, salt: handle.file.identity.salt, store: store)
            let move = SearchMove(readers: store.readers, writer: writer, me: me)
            for _ in 0..<2_000 {
                switch try await move.step(first: []) {
                case .finished, .waitingForCheckpoint:
                    // Every conversation's rows are written. The shipped gate can search them before the final durable stamp.
                    await connection.close()
                    return
                case .begun, .walked:
                    continue
                }
            }
            throw ShippedSearchFailure.moveDidNotFinish
        } catch {
            await connection.close()
            throw error
        }
    }
}

private enum ShippedSearchFailure: Error {
    case fellBack
    case missingCursor
    case unexpectedEvent(EventId)
    case unexpectedMarks
    case moveDidNotFinish
}

private struct ShippedSearchDamage: SearchDamageSink {
    func damaged(_ target: SearchRebuildTarget) async {}
}

private struct ShippedSearchPlaintext: SearchPlaintextSource {
    func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> SearchPlaintext { .waiting }
    func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SearchPlaintext { .waiting }
}

private struct ShippedSearchClock: SearchReceiveClock {
    let now: Int64

    func receiveLimit() -> ServerInstant { ServerInstant(milliseconds: now) }
}
