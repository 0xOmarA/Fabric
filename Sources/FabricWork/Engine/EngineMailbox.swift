internal import Synchronization

/// The engine loop's coalescing inbox: every event posted while the loop is busy waits here, and the loop takes
/// all of them at once before its next snapshot (DC 5.2, backbone 9.1).
///
/// One snapshot per batch instead of one per event keeps the loop's cost proportional to the work it does: after a
/// large catch-up thousands of live intents and a commit per step completion would otherwise queue one full
/// snapshot each, and a cancelled loop would work through that queue before it returned, holding a handover for
/// minutes. The wakeup stream buffers at most one wakeup, so nothing queues behind a cancelled loop either.
///
/// ```swift
/// let mailbox = EngineMailbox()
/// mailbox.post(.poke)
/// for await _ in mailbox.wakeups { absorb(mailbox.take()) }
/// ```
final class EngineMailbox: Sendable {
    /// The loop's wakeups, at most one buffered.
    let wakeups: AsyncStream<Void>
    /// The continuation of `wakeups`.
    private let wake: AsyncStream<Void>.Continuation
    /// Events posted since the loop last took them, in posting order.
    private let pending = Mutex<[EngineEvent]>([])

    /// An empty mailbox.
    init() {
        (wakeups, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// Queues an event and wakes the loop.
    func post(_ event: EngineEvent) {
        pending.withLock { $0.append(event) }
        wake.yield()
    }

    /// Wakes the loop without an event, when the news lives elsewhere (the change feed's subscription, which the
    /// loop drains itself).
    func signal() {
        wake.yield()
    }

    /// Takes every queued event, oldest first.
    func take() -> [EngineEvent] {
        pending.withLock { events in
            defer { events.removeAll() }
            return events
        }
    }

    /// Ends the wakeups; later posts are dropped by the loop, which no longer runs.
    func close() {
        wake.finish()
    }
}
