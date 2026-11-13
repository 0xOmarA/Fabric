import Testing

/// A test double that opts out of concurrency checking.
final class Counter: @unchecked Sendable {
    var count = 0
}

struct FooTests {
    @Test func counts() {
        // Arrange
        let counter = Counter()

        // Act
        counter.count += 1

        // Assert
        #expect(counter.count == 1)
    }
}
