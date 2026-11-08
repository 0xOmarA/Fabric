import Testing

/// A test that waits for the work it started.
struct ClockUserTests {
    /// Waits on an event with a bound, without an interval.
    func waitForEvent(timeout: Duration) async throws {}

    /// Ticks at an interval, without a timeout.
    func tick(every interval: Duration) async {}

    /// The arguments of an attribute before `func` are not its parameter list.
    @Sampled(timeout: .seconds(5), interval: .seconds(1)) func sample() async {}

    /// The generic clause before the parameter list is not read with it.
    func race<Timeout: Clock, Interval: DurationProtocol>(after delay: Interval, on clock: Timeout) async {}

    /// A label and its name on two lines stay two words, even with the name at the start of its line: `time` and
    /// `outcome` never read as `timeoutcome`.
    func record(time
outcome: Int, every interval: Duration) {}

    /// The work finishes.
    @Test func workFinishes() async throws {
        // Arrange
        let work = Work()

        // Act
        // eventually(...) and Task.yield() loops in a comment never count.
        work.log("eventually { } in a string")
        await Task.yield()
        for item in work.items {
            work.handle(item)
        }
        while let next = work.items.first(where: { $0.ready }) {
            work.handle(next)
        }
        await Task.yield()
        repeat {
            work.step()
        } while !work.done
        await Task.yield()
        try await work.waitForEvent(timeout: .seconds(1))
        let eventuallyConsistent = work.eventuallyConsistent
        work.keep(eventuallyConsistent)

        // Assert
        #expect(work.done)
    }
}
