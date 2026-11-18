import FabricAPI
import FabricCore
import FabricJSON
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The account runtime's server search adapter (`AccountServerSearch`, DC 14.9; CR-W6-14, CR-W6-15) over a recorded
/// `POST /search` answer: the page carries the server's `highlights` with its stored results, and a server that does
/// not search is told apart from a failed request. Behaviour against a real server is
/// `AccountServerSearchIntegrationTests`.
@Suite(.scratchDirectory)
struct AccountServerSearchTests {
    /// The room the request names.
    static let room = try! RoomId("!budget:example.org")

    /// A page's `highlights` travel with its results as user text, beside the result the adapter stored and the next
    /// batch the server offered.
    @Test func serverSearchPageCarriesHighlights() async throws {
        // Arrange
        let store = try await CompactionStore.make(named: "server-search")
        try await store.join(Self.room)
        let time = ManualTimeSource().timeSource
        let sender = AnsweringSearchSender(answer: .body(Self.answer), receivedAt: time.continuousNow)
        let islands = ServerSearchIslands(
            writer: store.writer, settlement: FetchedEventSettlement(account: CompactionStore.me, payloads: NoStoredPayloads()), time: time)
        let source = AccountServerSearch(sender: sender, account: CompactionStore.account, islands: islands)

        // Act
        let page = try await source.search(ServerSearchRequest(term: UserText("plans"), rooms: [Self.room], batch: nil))
        await store.writer.release()

        // Assert
        #expect(page.highlights == [UserText("planning"), UserText("plans")])
        #expect(page.results == [ServerSearchResult(event: try EventId("$planning:example.org"), room: Self.room, originServerTimestamp: 1_700_000_100_000)])
        #expect(page.continuation == .more(ServerSearchBatch(token: "page-2")))
        #expect(sender.targets == ["/_matrix/client/v3/search"])
    }

    /// A server that gives no profile with its results (tuwunel): the result's sender, whom the room's members do not
    /// hold, is asked for by their member event once, after the search and before the page is listed (owner report R14);
    /// a sender the members hold, as above, is never asked for.
    @Test func aResultsSenderWithoutAProfileIsAskedForOnce() async throws {
        // Arrange
        let store = try await CompactionStore.make(named: "server-search")
        try await store.join(Self.room)
        let time = ManualTimeSource().timeSource
        let sender = AnsweringSearchSender(answer: .body(Self.answerFromQuinn), receivedAt: time.continuousNow)
        let islands = ServerSearchIslands(
            writer: store.writer, settlement: FetchedEventSettlement(account: CompactionStore.me, payloads: NoStoredPayloads()), time: time)
        let source = AccountServerSearch(sender: sender, account: CompactionStore.account, islands: islands)

        // Act
        _ = try await source.search(ServerSearchRequest(term: UserText("plans"), rooms: [Self.room], batch: nil))
        await store.writer.release()

        // Assert
        #expect(sender.targets.count == 2)
        #expect(sender.targets.first == "/_matrix/client/v3/search")
        #expect(sender.targets.last?.contains("/state/m.room.member/") == true)
    }

    /// An answer FabricNet classified as `rejected(.unrecognized, status:)` (`M_UNRECOGNIZED`, a 404 or 405 without a
    /// Matrix body, a 501) is a server that does not search; any other refusal or failure stays a failed page of its
    /// failure class.
    @Test(arguments: [
        RejectionCase(failure: .rejected(.unrecognized, status: 400), expected: .unrecognized),
        RejectionCase(failure: .rejected(.unrecognized, status: 404), expected: .unrecognized),
        RejectionCase(failure: .rejected(.unrecognized, status: 405), expected: .unrecognized),
        RejectionCase(failure: .rejected(.unrecognized, status: 501), expected: .unrecognized),
        RejectionCase(failure: .rejected(.forbidden, status: 403), expected: .failed(.permanent)),
        RejectionCase(failure: .serverUnavailable(status: 502), expected: .failed(.serverTransient)),
    ])
    func serverThatDoesNotSearchIsUnrecognizedAndOtherFailuresKeepTheirClass(_ rejection: RejectionCase) async throws {
        // Arrange
        let store = try await CompactionStore.make(named: "server-search")
        let time = ManualTimeSource().timeSource
        let islands = ServerSearchIslands(
            writer: store.writer, settlement: FetchedEventSettlement(account: CompactionStore.me, payloads: NoStoredPayloads()), time: time)
        let sender = AnsweringSearchSender(answer: .failure(rejection.failure), receivedAt: time.continuousNow)
        let source = AccountServerSearch(sender: sender, account: CompactionStore.account, islands: islands)

        // Act
        let failure: ServerSearchFailure?
        do {
            _ = try await source.search(ServerSearchRequest(term: UserText("plans"), rooms: [Self.room], batch: nil))
            failure = nil
        } catch {
            failure = error
        }
        await store.writer.release()

        // Assert
        #expect(failure == rejection.expected)
    }

    /// One result, a stemmed match, with its context empty, the server's highlights and a next batch.
    static let answer = #"""
        {"search_categories":{"room_events":{"count":1,"highlights":["planning","plans"],"next_batch":"page-2","results":[{"rank":1.0,\#
        "result":{"event_id":"$planning:example.org","room_id":"!budget:example.org","type":"m.room.message","sender":"@alice:example.org",\#
        "origin_server_ts":1700000100000,"content":{"msgtype":"m.text","body":"planning session"}},\#
        "context":{"start":"t-before","end":"t-after","events_before":[],"events_after":[]}}]}}}
        """#

    /// `answer` (no `profile_info`, as tuwunel answers) from Quinn, whom the room's members do not hold: she spoke only
    /// in older history.
    static var answerFromQuinn: String {
        answer.replacingOccurrences(of: #""sender":"@alice:example.org""#, with: #""sender":"@quinn:example.org""#)
    }
}

/// One failure the coordinator reports and the page failure it must become.
struct RejectionCase: Sendable, CustomTestStringConvertible {
    /// What the coordinator throws.
    let failure: NetworkFailure
    /// What the adapter throws.
    let expected: ServerSearchFailure

    /// The failure, as the test case's name.
    var testDescription: String { "\(failure)" }
}

/// A coordinator stand-in answering every read alike and recording its targets.
final class AnsweringSearchSender: RequestSender {
    /// How every request is answered.
    enum Answer: Sendable {
        /// A 200 with this JSON body.
        case body(String)
        /// This failure.
        case failure(NetworkFailure)
    }

    /// The answer.
    private let answer: Answer
    /// The instant every answer is received at, on the test's clock.
    private let receivedAt: ContinuousClock.Instant
    /// The targets read so far.
    private let recorded = Mutex<[String]>([])

    /// A sender answering `answer`, received at `receivedAt`.
    init(answer: Answer, receivedAt: ContinuousClock.Instant) {
        self.answer = answer
        self.receivedAt = receivedAt
    }

    /// The targets read so far, in order.
    var targets: [String] {
        recorded.withLock { $0 }
    }

    /// Answered like a read.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try perform(endpoint, options: ReadOptions(base: options))
    }

    /// Records the read and answers it.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try perform(endpoint, options: options)
    }

    /// Records the target and answers.
    private func perform<E: Endpoint>(_ endpoint: E, options: ReadOptions) throws(NetworkFailure) -> Received<E.Response> {
        recorded.withLock { $0.append(endpoint.target) }
        switch answer {
        case .failure(let failure):
            throw failure
        case .body(let text):
            do throws(ResponseDecodingError) {
                let value = try E.decode(HTTPResponse(status: 200, body: .memory(Array(text.utf8))))
                return Received(value: value, receivedAt: receivedAt, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.base.trace, attempt: 1))
            } catch {
                throw .protocolViolation(error)
            }
        }
    }
}
