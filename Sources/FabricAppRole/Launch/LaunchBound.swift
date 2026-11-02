internal import Foundation

/// Measures how long the app role's main thread waits for a launch step before `finishLaunching` (the lock, the
/// notification delegate, the WebRTC self-test; backbone 1.4.1, PN 1.8.7).
///
/// The main thread has no run loop and no task to suspend yet, so the wait blocks the thread on the step's semaphore. In
/// the running app the bound is the system's real-time semaphore wait (`SemaphoreLaunchBound`, the role's one
/// real-time bound, chosen at its entry point); a test passes a bound it decides, so both outcomes of `BlockingWait`
/// are checked without waiting on real time (docs/TESTING.md rule 2).
///
/// ```swift
/// let attempt = BlockingWait.value(within: .seconds(5), on: SemaphoreLaunchBound(), orElse: .failed(errno: ETIMEDOUT)) {
///     await RoleLockTaker(time: time).takeAppLock(paths)
/// }
/// ```
nonisolated protocol LaunchBound: Sendable {
    /// Blocks the calling thread until `done` is signalled or the bound says `limit` has passed; which came first.
    func wait(on done: DispatchSemaphore, within limit: Duration) -> LaunchStepEnd
}

/// How a bounded launch step's wait ended.
nonisolated enum LaunchStepEnd: Sendable, Equatable {
    /// The step signalled that it finished.
    case finished
    /// The bound ran out first: the caller goes on with its fallback.
    case outOfTime
}
