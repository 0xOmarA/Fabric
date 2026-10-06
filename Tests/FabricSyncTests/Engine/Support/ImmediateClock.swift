import FabricCore
import Synchronization

/// A continuous clock whose sleeps end at once by moving the clock to their deadline: backoff sequences of the engine
/// run in no wall time while every delay is still measured and visible as elapsed clock time.
final class ImmediateClock: Clock {
    /// The current reading.
    private let reading = Mutex(ImmediateInstant(offset: .zero))

    /// A clock at its origin.
    init() {}

    /// The current reading.
    var now: ImmediateInstant {
        reading.withLock { $0 }
    }

    /// No resolution limit.
    var minimumResolution: Duration { .zero }

    /// Moves the clock to `deadline` (when later) and returns, unless the task is cancelled.
    func sleep(until deadline: ImmediateInstant, tolerance: Duration?) async throws {
        try Task.checkCancellation()
        reading.withLock { $0 = max($0, deadline) }
        await Task.yield()
    }

    /// The time source of a test: both clocks are this clock.
    var timeSource: TimeSource {
        TimeSource(continuous: self, suspending: self)
    }

    /// How far the clock has moved.
    var elapsed: Duration {
        now.offset
    }
}

/// An instant of an `ImmediateClock`.
struct ImmediateInstant: InstantProtocol {
    /// The offset from the clock's origin.
    let offset: Duration

    /// The instant `duration` later.
    func advanced(by duration: Duration) -> ImmediateInstant {
        ImmediateInstant(offset: offset + duration)
    }

    /// The duration to `other`.
    func duration(to other: ImmediateInstant) -> Duration {
        other.offset - offset
    }

    /// Orders by offset.
    static func < (lhs: ImmediateInstant, rhs: ImmediateInstant) -> Bool {
        lhs.offset < rhs.offset
    }
}
