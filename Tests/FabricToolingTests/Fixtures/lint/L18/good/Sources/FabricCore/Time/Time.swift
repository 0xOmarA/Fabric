/// The system clocks.
package struct TimeSource {
    /// The clocks of the running system.
    package static let system = TimeSource(continuous: ContinuousClock(), suspending: SuspendingClock())
}
