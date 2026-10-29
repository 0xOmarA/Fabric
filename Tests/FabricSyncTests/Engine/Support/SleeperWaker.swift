import FabricTestTime

/// Wakes each sleeper of a manual time source's continuous clock as soon as it parks, by advancing the source exactly
/// to its deadline (backbone 3.7): an engine's backoff sequence runs in no wall time while every delay is still
/// measured and visible as clock time, and nothing reads, waits on or polls real time.
///
/// The waker parks on the clock's sleeper count, so it moves time only after the code under test went to sleep, and
/// only by the distance to the earliest deadline. It replaces the free-running `ImmediateClock` the engine tests used
/// before the manual clock existed; a test cancels the waker before it asserts.
///
/// ```swift
/// let time = ManualTimeSource()
/// let waker = SleeperWaker.start(time)
/// defer { waker.cancel() }
/// let outcome = try await local.run(observer: observer, time: time.timeSource) { ... }
/// ```
enum SleeperWaker {
    /// Starts waking `time`'s continuous sleepers until the returned task is cancelled.
    static func start(_ time: ManualTimeSource) -> Task<Void, Never> {
        Task {
            while case .reached = await time.continuous.sleepers(atLeast: 1) {
                guard let next = time.nextDeadline else {
                    continue
                }
                await time.advance(by: next.after)
            }
        }
    }
}
