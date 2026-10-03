package import FabricCore
package import FabricStore

/// Why an owner-side work loop (importer, engine, job drain) stopped; `AccountRuntime` maps it to its
/// `LoopExit` (backbone 6.4).
package enum WorkStop: Error, Sendable, Equatable {
    /// This process no longer owns the store; the next owner resumes from the committed state.
    case ownershipLost
}

/// The `CommitContext` of the work loops' transactions, supplied by the runtime (attention facts in the app,
/// `.none` in the agent, backbone 2.3).
package struct WriteContextSource: Sendable {
    /// Produces the context of one transaction.
    private let make: @Sendable () -> CommitContext

    /// A source over the runtime's provider.
    package init(_ make: @escaping @Sendable () -> CommitContext) {
        self.make = make
    }

    /// No attention facts, both instants read from the continuous clock at BEGIN.
    package static let withoutAttention = WriteContextSource(attentionless)

    /// The context of the next transaction.
    func context() -> CommitContext {
        make()
    }

    /// A context without attention facts at the current continuous instant.
    private static func attentionless() -> CommitContext {
        let instant = ContinuousClock.now
        return CommitContext(attention: .none, now: instant, receivedAt: instant)
    }
}

/// The source of backoff jitter (backbone 4.6); tests fix it so delays are exact.
package struct JitterSource: Sendable {
    /// Draws one factor.
    private let draw: @Sendable () -> Jitter

    /// A source over a drawing function.
    package init(_ draw: @escaping @Sendable () -> Jitter) {
        self.draw = draw
    }

    /// Uniform in (0, 1], the production source.
    package static let random = JitterSource { Jitter.random() }

    /// Always 1: the full backoff delay.
    package static let none = JitterSource { Jitter.none }

    /// The next factor.
    func next() -> Jitter {
        draw()
    }
}

/// Elapsed time and sleeps on an injected `Clock<Duration>` (backbone 3.7: deadlines and backoff on the
/// continuous clock, never the wall clock).
///
/// Instants of an existential clock cannot be compared directly, so the engine measures every instant as the
/// duration since its own start.
struct EngineClock: Sendable {
    /// The duration since this clock was made.
    let elapsed: @Sendable () -> Duration
    /// Sleeps for a duration; throws when the task is cancelled.
    let sleep: @Sendable (Duration) async throws(CancellationError) -> Void

    /// A clock over `clock`, starting now.
    init(_ clock: any Clock<Duration>) {
        self = Self.opened(clock)
    }

    /// Builds the closures over the concrete clock type.
    ///
    /// `Clock.sleep` throws untyped errors, but a clock only ends a sleep early on cancellation; any error a
    /// clock throws is reported as `CancellationError`, since every caller stops waiting either way.
    private static func opened<Concrete: Clock<Duration>>(_ clock: Concrete) -> EngineClock {
        let start = clock.now
        return EngineClock(
            elapsed: { start.duration(to: clock.now) },
            sleep: { duration throws(CancellationError) in
                do {
                    try await clock.sleep(until: clock.now.advanced(by: duration), tolerance: nil)
                } catch {
                    throw CancellationError()
                }
            })
    }

    /// A clock from its closures.
    private init(
        elapsed: @escaping @Sendable () -> Duration,
        sleep: @escaping @Sendable (Duration) async throws(CancellationError) -> Void
    ) {
        self.elapsed = elapsed
        self.sleep = sleep
    }
}
