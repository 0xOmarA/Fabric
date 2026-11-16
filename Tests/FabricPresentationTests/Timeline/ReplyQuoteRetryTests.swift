import FabricAPI
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// A reply whose target the store lacks, in a conversation where nothing new arrives (DC 8.8): a fetch of the target
/// that failed is asked again at the best-effort backoff on the timeline's retry clock, without waiting for a commit to
/// the room, and a target that keeps failing is never asked for more often than that pace, however often the view reads.
/// Before the fix the timeline asked again only when a commit touched the room, and the loader answered that ask from
/// its retry instant without a request or a commit, so in a quiet conversation the quote stayed missing for good.
///
/// No test here waits on a retry it has not seen waiting: each first checks that the failed fetch left a retry waiting
/// and fails with a sentence when it did not, and only then waits for that retry to park on the manual clock.
@MainActor
@Suite(.scratchDirectory)
struct ReplyQuoteRetryTests {
    /// The first fetch of the target fails with a 503; nothing else happens in the room. Once the 2 s backoff has
    /// passed on the manual clock the timeline asks again, the server answers, and the quote shows the target.
    @Test func aFailedFetchOfAQuotedMessageIsAskedAgainWhileTheConversationIsQuiet() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(ReplyQuoteTests.room, name: "Replies", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([ReplyQuoteTests.reply(at: 1_700_000_200_000)])
        let time = ManualTimeSource()
        let server = FailingEventServer(events: [ReplyQuoteTests.target: ReplyQuoteTests.targetJSON], failures: 1, time: time)
        let frames = TestFrames()
        let timeline = TimelineModel(
            context: store.timelineContext(frames: frames, events: store.loader(server: server, time: time), retryClock: time.timeSource.continuous),
            room: ReplyQuoteTests.room, thread: .main)
        await frames.run { ReplyQuoteTests.quote(in: timeline)?.target == .missing(.unavailable) }
        await timeline.untilReplyTargetsAsked()
        let waiting = timeline.replyTargetsWaiting
        guard waiting == 1 else {
            Issue.record("the failed fetch of the quoted message left no retry waiting on the timeline's clock")
            await store.release()
            return
        }
        await time.continuous.sleepers(atLeast: 1)
        let whileFailing = ReplyQuoteTests.quote(in: timeline)?.target

        // Act
        await time.continuous.advance(by: .seconds(2))
        await frames.run { if case .shown = ReplyQuoteTests.quote(in: timeline)?.target { true } else { false } }
        let resolved = ReplyQuoteTests.quote(in: timeline)
        let requests = server.requestTimes.count
        await store.release()

        // Assert
        #expect(whileFailing == .missing(.unavailable))
        #expect(ReplyQuoteTests.document(of: resolved) != nil)
        #expect(requests == 2)
    }

    /// A missing event whose fetch fails with a 503 every time, read again after every failure as the failed fetch's
    /// commit makes the view read: over 50 minutes the requests go out 2 s, 4 s, 8 s ... 512 s apart, then every 600 s,
    /// never more often and never further apart. Before the fix each read restarted the waiting retry from 2 s, so once
    /// the loader's own backoff had grown the requests drifted apart to about 17 minutes. Each round waits for the failed
    /// fetch to wait out its backoff, then wants the event again as the read its failure's commit brings does.
    @Test func aMissingEventThatKeepsFailingIsAskedAtTheGrowingPaceAcrossReads() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(ReplyQuoteTests.room, name: "Replies", members: [PresentationStore.alice, PresentationStore.bob])
        let time = ManualTimeSource()
        let server = FailingEventServer(events: [:], failures: Int.max, time: time)
        let fetches = MissingEventFetches(events: store.loader(server: server, time: time), clock: time.timeSource.continuous, census: store.feed.census)
        let wanted: Set = [PinnedEventReference(room: ReplyQuoteTests.room, event: ReplyQuoteTests.target)]

        // Act
        fetches.want(wanted)
        for round in 1...12 {
            await time.continuous.sleepers(atLeast: 1)
            fetches.want(wanted)
            await fetches.untilIdle()
            await time.continuous.sleepers(atLeast: 1)
            guard let next = time.nextDeadline else {
                Issue.record("round \(round): no retry waits on the clock")
                break
            }
            await time.continuous.advance(by: next.after)
        }
        await time.continuous.sleepers(atLeast: 1)
        let times = server.requestTimes
        let gaps = zip(times.dropFirst(), times).map { $0 - $1 }
        fetches.stop()
        await store.release()

        // Assert
        let expected: [Duration] = [2, 4, 8, 16, 32, 64, 128, 256, 512, 600, 600, 600].map { .seconds($0) }
        #expect(gaps == expected)
    }
}

/// A homeserver that fails the first `failures` fetches by ID with a 503, then answers them from a script (404 for an
/// ID it does not hold), and refuses everything else; it stamps each fetch with the manual clock's reading.
final class FailingEventServer: RequestSender {
    /// The events it holds, by ID.
    private let events: [EventId: String]
    /// The clock fetches are stamped on.
    private let time: ManualTimeSource
    /// The failures still to give and the stamps of the fetches.
    private let state: Mutex<(failures: Int, times: [ContinuousClock.Instant])>

    /// A server holding `events` that fails the first `failures` fetches.
    init(events: [EventId: String], failures: Int, time: ManualTimeSource) {
        self.events = events
        self.time = time
        state = Mutex((failures, []))
    }

    /// When each fetch by ID arrived.
    var requestTimes: [ContinuousClock.Instant] {
        state.withLock { $0.times }
    }

    /// Fails or answers a fetch by ID.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard E.operation == .getOneRoomEvent, let fetch = endpoint as? GetOneRoomEvent else {
            throw .rejected(.unrecognized, status: 404)
        }
        let now = time.timeSource.continuousNow
        let fails = state.withLock { state -> Bool in
            state.times.append(now)
            guard state.failures > 0 else {
                return false
            }
            state.failures -= 1
            return true
        }
        guard !fails else {
            throw .serverUnavailable(status: 503)
        }
        guard let json = events[fetch.eventId] else {
            throw .rejected(.notFound, status: 404)
        }
        do throws(ResponseDecodingError) {
            let value = try E.decode(HTTPResponse(status: 200, body: .memory(Array(json.utf8))))
            return Received(value: value, receivedAt: now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

extension PresentationStore {
    /// DC's `EventLoader` over this store, fetching from `server` on `time`, so its retry instants follow the clock the
    /// test moves.
    func loader(server: FailingEventServer, time: ManualTimeSource) -> EventLoader {
        EventLoader(
            sender: server, account: Self.account, readers: readers, writer: writer,
            settlement: FetchedEventSettlement(account: Self.me, payloads: NoStoredPayloads()), time: time.timeSource)
    }
}
