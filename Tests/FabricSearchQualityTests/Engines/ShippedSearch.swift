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
    /// The shipped account seam that supplies corrections to the results page.
    private let search: any AccountMessageSearch
    private let directory: CorpusDirectory
    private let dates: QueryDateContext
    private let cursors = Mutex<[String: Continuation]>([:])
    private let recordedGaps = Mutex<[String: String]>([:])

    private let recordedFirstTexts = Mutex<[String: [MessageID: String]]>([:])
    /// The query actually searched when the first relevant page came from a spelling correction.
    private let recordedCorrections = Mutex<[String: String]>([:])

    /// A continuation belongs to the query the engine actually ran.
    private struct Continuation: Sendable {
        /// The file cursor.
        let cursor: MessagePageCursor
        /// The original or corrected query used to create it.
        let text: String
    }

    var gaps: [String: String] { recordedGaps.withLock { $0 } }

    /// The first page's text as the reader returned it.
    func firstTexts(for query: String) -> [MessageID: String] {
        recordedFirstTexts.withLock { $0[query] ?? [:] }
    }

    /// The corrected query that supplied the first relevant page, if there was one.
    func searchedAs(for query: String) -> String? {
        recordedCorrections.withLock { $0[query] }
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
            return ShippedSearch(store: store, search: search, corpus: corpus)
        } catch {
            await store.writer.release()
            throw error
        }
    }

    private init(store: CorpusEventStore, search: any AccountMessageSearch, corpus: Corpus) {
        self.store = store
        self.search = search
        pager = search.pager()
        directory = CorpusDirectory(corpus, rooms: store.rooms)
        dates = QueryDateContext(
            now: Date(timeIntervalSince1970: Double(corpus.now) / 1_000), timeZone: TimeZone(identifier: corpus.clock.timeZone) ?? .gmt)
    }

    func close() async {
        await store.writer.release()
    }

    func page(_ request: YardstickRequest) async throws -> YardstickPage {
        let sort: SearchSort =
            switch request.order {
            case .relevant: .relevance
            case .newest: .newest
            case .oldest: .oldest
            }
        let after: Continuation?
        if let token = request.after {
            guard let cursor = cursors.withLock({ $0[token.token] }) else {
                throw ShippedSearchFailure.missingCursor
            }
            after = cursor
        } else {
            after = nil
        }
        let parsed = SearchQueryParser.parse(after?.text ?? request.query, dates: dates)
        let resolved = await parsed.resolved(by: directory)
        guard let structured = resolved.structured, !structured.isEmpty else {
            return gap("query did not resolve to a searchable clause", for: request)
        }
        let page = MessagePageRequest(
            typed: UserText(parsed.text), query: structured, sort: sort, scope: .account, visible: .everything, after: after?.cursor, sequence: 1)
        let answer: MessagePageAnswer
        let searched: String
        do {
            (answer, searched) = try await results(page, parsed: parsed)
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
            if searched != request.query {
                recordedCorrections.withLock { $0[request.query] = searched }
            }
        }
        let next = answer.next.map { cursor in
            let token = YardstickCursor(token: UUID().uuidString)
            cursors.withLock { $0[token.token] = Continuation(cursor: cursor, text: searched) }
            return token
        }
        return YardstickPage(
            hits: hits, next: next,
            work: CountedWork(
                examined: answer.work.matchesExamined, steps: answer.work.statementSteps, pageRequests: answer.work.pageRequests,
                matchesScored: answer.work.matchesExamined))
    }

    /// Runs the typed request first. Like the results page, only an empty first page may be replaced by a correction.
    private func results(_ request: MessagePageRequest, parsed: ParsedSearchQuery) async throws -> (MessagePageAnswer, String) {
        let answer = try await filePage(request)
        guard request.after == nil, answer.hits.isEmpty,
            let corrected = await SpellingHelp.correctedText(in: parsed, suggestion: { word in
                (try? await search.corrections(of: UserText(word), visible: .everything))?.first?.word.revealForDisplay()
            }),
            let query = await SearchQueryParser.parse(corrected, dates: dates).resolved(by: directory).structured
        else {
            return (answer, parsed.text)
        }
        let replacement = try await filePage(MessagePageRequest(
            typed: UserText(corrected), query: query, sort: request.sort, scope: request.scope, visible: request.visible, after: nil,
            pageSize: request.pageSize, sequence: request.sequence))
        return replacement.hits.isEmpty ? (answer, parsed.text) : (replacement, corrected)
    }

    /// Requires the shipped search file to answer every request.
    private func filePage(_ request: MessagePageRequest) async throws -> MessagePageAnswer {
        guard case .page(let answer) = try await pager.page(request), answer.answeredBy == .searchFile else {
            throw ShippedSearchFailure.fellBack
        }
        return answer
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
