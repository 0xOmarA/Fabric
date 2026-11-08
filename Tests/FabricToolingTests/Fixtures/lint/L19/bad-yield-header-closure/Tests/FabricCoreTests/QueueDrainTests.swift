import Testing

/// A test that waits for the queue it filled to drain.
struct QueueDrainTests {
    /// The queue drains.
    @Test func queueDrains() async throws {
        // Arrange
        let queue = Queue(items: [1, 2, 3])

        // Act
        while let next = queue.items.first(where: { $0 > 0 }) {
            await Task.yield()
            queue.remove(next)
        }
        for item in queue.items.filter({ $0 > 0 }) {
            await Task.yield()
            queue.remove(item)
        }

        // Assert
        #expect(queue.items.isEmpty)
    }
}
