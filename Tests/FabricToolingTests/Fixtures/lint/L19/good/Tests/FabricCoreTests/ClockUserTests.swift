import Testing

/// A test that waits for the work it started.
struct ClockUserTests {
    /// Waits on an event with a bound, without an interval.
    func waitForEvent(timeout: Duration) async throws {}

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
