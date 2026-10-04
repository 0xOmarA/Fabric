/// How far `RequestCoordinator.follow` has got through the machine's network observations, read through
/// `RequestCoordinator.networkFollowProgress`.
///
/// Whoever drives observations and the coordinator's clock (the integration fixtures, the unit tests) must
/// know that the coordinator applied an observation before it moves the clock, and that a debounce whose
/// settle time passed has fired before it sends the next observation; otherwise a late observation arms its
/// timer after the clock moved and the next change cancels it. Counting scheduler turns cannot tell, so the
/// coordinator reports both facts itself.
///
/// ```swift
/// let before = await coordinator.networkFollowProgress.observationsApplied
/// network.yield(.pathSatisfied(PrimaryInterface(name: "en7")))
/// // wait until `observationsApplied > before`, move the clock, then wait until `debounce != .due`
/// ```
package struct NetworkFollowProgress: Sendable, Equatable {
    /// The observations `follow` has applied: a wake once its epoch advanced, a path change once its debounce
    /// timer is started. Saturates at `Int.max`.
    package let observationsApplied: Int
    /// Where the epoch debounce stands on the coordinator's clock.
    package let debounce: DebounceProgress
}

/// Where the epoch debounce stands, so a driver of the clock can tell a debounce still settling from one
/// whose timer is about to advance the epoch.
package enum DebounceProgress: Sendable, Equatable {
    /// No epoch advance is waiting.
    case idle
    /// An advance waits for a settle time that has not passed on the coordinator's clock.
    case settling
    /// The settle time passed and the timer has not fired yet: the epoch advances as soon as it runs.
    case due
}
