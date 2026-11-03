import FabricTestTime
import Synchronization

/// The instants a fixture's transactions commit at (`CommitContext.now` and `receivedAt`): a start the fixture fixes
/// once, moved only by `advance(by:)`, never read from the system clock (docs/TESTING.md rule 2).
///
/// The ledger compares commit instants only with each other (a live candidate's arrival with the instant its key or
/// context arrives, PN 1.7.6's 30-minute late-sound window; a ring's receipt with its key's transaction, PN 1.9), so
/// a test that sets them exactly can put an instant one nanosecond either side of a bound. The start comes from a
/// manual clock's continuous reading (`ManualClock.continuousInstant`): an anchor the clock never compares with real
/// time.
///
/// ```swift
/// let arrival = fixture.instants.now
/// fixture.instants.advance(by: .seconds(29 * 60 + 59))
/// try await fixture.decrypt(room, event, type: "m.room.message", content: hello)   // commits at arrival + 29:59
/// ```
final class CommitInstants: Sendable {
    /// The instant the fixture started at.
    let start: ContinuousClock.Instant
    /// How far the commit instant has moved from `start`.
    private let elapsed = Mutex<Duration>(.zero)

    /// Instants starting at the continuous reading of `clock` now.
    init(of clock: ManualClock) {
        start = clock.continuousInstant
    }

    /// The instant the next transaction commits at, unless the test names another.
    var now: ContinuousClock.Instant {
        start.advanced(by: elapsed.withLock { $0 })
    }

    /// The instant `offset` after `start`, for a test that names a transaction's instant without moving `now`.
    func at(_ offset: Duration) -> ContinuousClock.Instant {
        start.advanced(by: offset)
    }

    /// Moves `now` on by `duration`, as the time between two of the owner's transactions.
    func advance(by duration: Duration) {
        elapsed.withLock { $0 += duration }
    }
}
