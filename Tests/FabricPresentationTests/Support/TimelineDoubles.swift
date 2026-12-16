import FabricAPI
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestTime
import Foundation
import Synchronization

/// A pagination controller stand-in that records every demand and answers each one only when the test releases it,
/// so a test sees how many requests a model has in flight.
final class RecordingPagination: PaginationRequesting {
    /// The demands received and the requests waiting for release.
    private let state = Mutex(PaginationRecord())

    /// A recorder with nothing received.
    init() {}

    /// The demands received, in order.
    var demands: [PaginationDemand] {
        state.withLock { $0.demands }
    }

    /// Records `demand` and waits until `releaseAll(with:)`.
    func paginate(_ demand: PaginationDemand) async -> PaginationResult {
        await withCheckedContinuation { (continuation: CheckedContinuation<PaginationResult, Never>) in
            let watchers = state.withLock { state in
                state.demands.append(demand)
                state.waiting.append(continuation)
                defer { state.watchers.removeAll() }
                return state.watchers
            }
            for watcher in watchers {
                watcher.resume()
            }
        }
    }

    /// Suspends until a request waits for release, or until the calling task is cancelled (which then fails on its
    /// demands); a model that never asks leaves the test parked for the runner's no-progress watchdog.
    func untilWaiting() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let ready = state.withLock { state -> Bool in
                    guard state.waiting.isEmpty, !Task.isCancelled else {
                        return true
                    }
                    state.watchers.append(continuation)
                    return false
                }
                if ready {
                    continuation.resume()
                }
            }
        } onCancel: {
            let watchers = state.withLock { state in
                defer { state.watchers.removeAll() }
                return state.watchers
            }
            for watcher in watchers {
                watcher.resume()
            }
        }
    }

    /// Answers every waiting request with `result`.
    func releaseAll(with result: PaginationResult) {
        let waiting = state.withLock { state in
            defer { state.waiting.removeAll() }
            return state.waiting
        }
        for request in waiting {
            request.resume(returning: result)
        }
    }
}

/// The recorder's mutable state.
private struct PaginationRecord {
    /// Demands received.
    var demands: [PaginationDemand] = []
    /// Requests waiting for release.
    var waiting: [CheckedContinuation<PaginationResult, Never>] = []
    /// Tests waiting for a request.
    var watchers: [CheckedContinuation<Void, Never>] = []
}

/// An outgoing repository stand-in with no outgoing items.
struct NoEchoes: EchoSource {
    /// No items.
    func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        []
    }
}

/// An echo clock that always reads one instant.
struct FixedEchoClock: EchoClock {
    /// The instant.
    let instant: ServerInstant

    /// A clock reading `instant`.
    init(_ instant: ServerInstant) {
        self.instant = instant
    }

    /// The instant.
    nonisolated func now() -> ServerInstant {
        instant
    }

    /// A fixed clock never reaches a later instant: the sleep ends at once.
    func sleep(until instant: ServerInstant) async throws {
        throw CancellationError()
    }
}

/// Timeline contexts over a presentation store.
extension PresentationStore {
    /// A timeline context of the store's account with `frames`, `pagination` and `warm`, formatting in UTC with the
    /// POSIX locale so day separators do not depend on the machine; its models follow `feed`, the store's own by default.
    @MainActor
    func timelineContext(
        frames: TestFrames, pagination: RecordingPagination = RecordingPagination(), warm: WarmTimelines = WarmTimelines(),
        reader: (any SnapshotReading)? = nil, events: any EventFetching = RecordingFetches(), feed: ChangeFeed? = nil,
        echoes: any EchoSource = NoEchoes(), clock: any EchoClock = FixedEchoClock(ServerInstant(milliseconds: 1_700_000_200_000)),
        retryClock: (any Clock<Duration>)? = nil
    ) -> TimelineContext {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        return TimelineContext(
            account: Self.account, ownUser: Self.me, ownDevice: Self.device, reader: reader ?? readers, feed: feed ?? self.feed, scheduler: frames,
            pagination: pagination,
            events: events, retryClock: retryClock ?? ManualTimeSource().timeSource.continuous, echoes: echoes, freshness: FreshnessBoard(), warm: warm,
            formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX")), clock: clock)
    }
}

/// A loader stand-in that records every fetch and stores nothing, answering that the event is not available.
final class RecordingFetches: EventFetching {
    /// The fetches asked for, in order.
    private let asked = Mutex<[FetchRequest]>([])

    /// A recorder with nothing asked.
    init() {}

    /// The fetches asked for, in order.
    var requests: [FetchRequest] {
        asked.withLock { $0 }
    }

    /// Records the fetch.
    func fetch(_ event: EventId, in room: RoomId) async -> EventLoad {
        asked.withLock { $0.append(FetchRequest(event: event, room: room)) }
        return .unavailable(.ownershipLost)
    }
}

/// One fetch a view asked for.
struct FetchRequest: Sendable, Equatable {
    /// The event.
    let event: EventId
    /// Its room.
    let room: RoomId
}

/// A homeserver that answers `GET /rooms/{room}/event/{id}` from a script (an event's JSON text by ID, 404 for every
/// other ID) and refuses every other request, counting the fetches of each ID.
final class ScriptedEventServer: RequestSender {
    /// The events it holds, by ID.
    private let events: [EventId: String]
    /// The fetches answered, by ID.
    private let fetched = Mutex<[EventId: Int]>([:])

    /// A server holding `events`.
    init(events: [EventId: String]) {
        self.events = events
    }

    /// How many times `event` was fetched.
    func fetches(of event: EventId) -> Int {
        fetched.withLock { $0[event] ?? 0 }
    }

    /// Answers a fetch by ID from the script.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard E.operation == .getOneRoomEvent, let fetch = endpoint as? GetOneRoomEvent else {
            throw .rejected(.unrecognized, status: 404)
        }
        fetched.withLock { $0[fetch.eventId, default: 0] += 1 }
        guard let json = events[fetch.eventId] else {
            throw .rejected(.notFound, status: 404)
        }
        do throws(ResponseDecodingError) {
            let value = try E.decode(HTTPResponse(status: 200, body: .memory(Array(json.utf8))))
            return Received(value: value, receivedAt: PresentationStore.clock.continuousInstant, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

/// The store's loader of events by ID.
extension PresentationStore {
    /// DC's `EventLoader` over this store, fetching from `server` on clocks nothing advances: a fetch's outcome is
    /// remembered for good, so no test here waits for the loader's time to pass.
    func loader(server: ScriptedEventServer) -> EventLoader {
        EventLoader(
            sender: server, account: Self.account, readers: readers, writer: writer,
            settlement: FetchedEventSettlement(account: Self.me, payloads: NoStoredPayloads()), time: ManualTimeSource().timeSource)
    }
}
