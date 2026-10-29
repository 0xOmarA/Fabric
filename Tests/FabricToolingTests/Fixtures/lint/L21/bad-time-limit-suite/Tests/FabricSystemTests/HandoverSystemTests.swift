import Testing

/// A suite-wide limit spread over several lines.
@Suite(
    .serialized,
    .timeLimit(
        .minutes(10)))
struct HandoverSystemTests {
    @Test func handoverKeepsTheQueue() {
        // Arrange
        // Act
        // Assert
        #expect(true)
    }
}
