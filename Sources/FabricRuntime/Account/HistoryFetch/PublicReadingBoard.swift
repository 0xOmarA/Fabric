package import FabricCore
internal import FabricStore
internal import Synchronization

/// What a search asks of the reading of public rooms not joined (OWNER-5, lead 2026-11-25): a room made world-readable
/// after the last pass, or a new message in one already read, is found by the search that asks for it, not an hour
/// later. A search asks before its first page (`ask()`); the reading's loop starts a pass at once, even while joined
/// conversations still wait for their history, and ends its first round when every listed room is opened, refreshed
/// and given its newest page; the search waits for that round for at most `searchWait` (`waitForRound`), then answers
/// from the store and says whether public rooms were still being read.
///
/// ```swift
/// if let round = board.ask(), await board.waitForRound(round, within: PublicReadingBoard.searchWait, time: time) == .read { ... }
/// ```
package final class PublicReadingBoard: Sendable {
    /// How long a search waits for the round it asked for: under the moment a person notices.
    package static let searchWait = Duration.milliseconds(1_500)
    /// How long a refreshed room counts as current for a search's round: a room refreshed this recently is not asked
    /// for its newest page again, so many searches in a row cost one refresh.
    package static let freshFor = Duration.seconds(30)

    /// Whether the reading runs in this process.
    private let running: Bool
    /// The rounds.
    private let memory = Mutex(PublicReadingMemory())
    /// Wakes the loop.
    private let wakes = TrackedFanOut<Void>(buffering: .bufferingNewest(1))
    /// Tells waiting searches a round ended.
    private let rounds = TrackedFanOut<Void>(buffering: .bufferingNewest(1))

    /// A board; `running` false when this process does not read public rooms (the agent, or the switch off).
    package init(running: Bool) {
        self.running = running
    }

    /// Asks for a pass now; the round that answers it, or nil when no reading runs here.
    package func ask() -> UInt64? {
        guard running else {
            return nil
        }
        let round = memory.withLock { memory in
            memory.asked = true
            return memory.started + 1
        }
        wakes.publish(())
        return round
    }

    /// Waits until round `round` ended or `within` passed on `time`'s continuous clock.
    package func waitForRound(_ round: UInt64, within: Duration, time: TimeSource) async -> PublicReadingWait {
        let clock = OpenedClock.continuous(of: time)
        let ended = rounds.subscribe()
        if memory.withLock({ $0.ended >= round }) {
            return .read
        }
        return await withTrackedTaskGroup(in: time.activity, of: PublicReadingWait.self) { group in
            group.addTask("publicReading.round") {
                for await _ in ended where self.hasEnded(round) {
                    return .read
                }
                return .stillReading
            }
            group.addTask("publicReading.budget") {
                try? await clock.sleep(for: within)
                return .stillReading
            }
            let first = await group.next() ?? .stillReading
            group.cancelAll()
            return first
        }
    }

    /// Whether round `round` ended.
    private func hasEnded(_ round: UInt64) -> Bool {
        memory.withLock { $0.ended >= round }
    }

    /// The passes started so far.
    package var passesStarted: UInt64 {
        memory.withLock { $0.started }
    }

    /// The loop's wakeups.
    func wakeups() -> TrackedStream<Void> {
        wakes.subscribe()
    }

    /// A pass starts: whether a search asked for it (and the ask is taken).
    func passStarts() -> Bool {
        memory.withLock { memory in
            memory.started += 1
            let asked = memory.asked
            memory.asked = false
            return asked
        }
    }

    /// The first round of the pass that started last ended: every listed room opened, refreshed and paged once.
    func roundEnded() {
        memory.withLock { $0.ended = $0.started }
        rounds.publish(())
    }

    /// Ends both streams (the lease ended).
    package func finish() {
        wakes.finish()
        rounds.finish()
    }
}

/// The board's counters.
struct PublicReadingMemory: Sendable {
    /// Passes started.
    var started: UInt64 = 0
    /// The last pass whose first round ended.
    var ended: UInt64 = 0
    /// Whether a search asked since the last pass started.
    var asked = false
}

/// How a search's wait for the public rooms ended.
package enum PublicReadingWait: Sendable, Equatable {
    /// The round it asked for ended: what the public rooms hold now is in the store.
    case read
    /// Still reading: messages of public rooms may be missing from this answer.
    case stillReading
}
