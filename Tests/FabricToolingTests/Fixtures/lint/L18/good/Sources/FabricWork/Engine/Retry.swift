/// Retries a failed attempt after a pause.
package struct Retry {
    /// The pause runs on the injected clock; `Task.sleep` and `ContinuousClock()` in a comment never count.
    package let clock: OpenedClock
    /// The source time comes from.
    package let time: TimeSource

    /// Takes its clock from the caller.
    package init(time: TimeSource) {
        self.time = time
        clock = OpenedClock(time.continuous, activity: time.activity)
    }

    /// Pauses on the injected clock.
    package func pause() async throws {
        try await clock.sleep(for: .seconds(1))
        log("Task.sleep(for: .seconds(1)) in a string")
    }

    /// The wall clock is L4's, never L18's.
    package func stamp() -> Date {
        Date()
    }
}
