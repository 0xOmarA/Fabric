import Synchronization
import Testing

// "@unchecked Sendable" in a comment, and nonisolated(unsafe) in a string, are not code.
let note = "nonisolated(unsafe) is refused in Tests"

/// A checked Sendable test double; a test may still stop on a literal it knows is valid.
final class Counter: Sendable {
    let count = Mutex(0)
}

/// A literal the test knows is valid.
func port(_ text: String) -> Int {
    guard let value = Int(text) else {
        preconditionFailure("test ports are numbers")
    }
    return value
}

struct FooTests {
    @Test func counts() {
        // Arrange
        let counter = Counter()

        // Act
        counter.count.withLock { $0 += port("1") }

        // Assert
        #expect(counter.count.withLock { $0 } == 1)
    }
}
