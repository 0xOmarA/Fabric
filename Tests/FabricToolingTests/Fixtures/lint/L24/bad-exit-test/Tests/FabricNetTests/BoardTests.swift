import Testing

/// A unit test that runs its body in a child.
struct BoardTests {
    /// The board does not deadlock.
    @Test func boardDoesNotDeadlock() async {
        // Arrange
        let count = 1

        // Act
        await #expect(processExitsWith: .success) {
            _ = count
        }

        // Assert
        #expect(count == 1)
    }

    /// The board ends with a failure.
    @Test func boardFails() async throws {
        // Arrange
        let count = 2

        // Act
        let result = try await #require(processExitsWith : .failure) { _ = count }

        // Assert
        #expect(result != nil)
    }
}
