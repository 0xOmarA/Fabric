import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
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

    /// Suspends until a request waits for release.
    func untilWaiting() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state -> Bool in
                guard state.waiting.isEmpty else {
                    return true
                }
                state.watchers.append(continuation)
                return false
            }
            if ready {
                continuation.resume()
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

/// A pagination controller stand-in that answers every demand at once with one result.
struct AnsweringPagination: PaginationRequesting {
    /// The answer.
    let result: PaginationResult

    /// Answers `demand` with `result`.
    func paginate(_ demand: PaginationDemand) async -> PaginationResult {
        result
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

/// Timeline contexts over a presentation store.
extension PresentationStore {
    /// A timeline context of the store's account with `frames`, `pagination` and `warm`, formatting in UTC with the
    /// POSIX locale so day separators do not depend on the machine.
    @MainActor
    func timelineContext(
        frames: TestFrames, pagination: RecordingPagination = RecordingPagination(), warm: WarmTimelines = WarmTimelines(),
        reader: (any SnapshotReading)? = nil
    ) -> TimelineContext {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        return TimelineContext(
            account: Self.account, ownUser: Self.me, reader: reader ?? readers, feed: feed, scheduler: frames, pagination: pagination,
            echoes: NoEchoes(), freshness: FreshnessBoard(), warm: warm,
            formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX")))
    }
}
