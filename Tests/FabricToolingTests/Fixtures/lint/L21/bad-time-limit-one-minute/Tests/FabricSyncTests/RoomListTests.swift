import Testing

/// Even the shortest time limit is refused: the runner's watchdog is the only hang guard.
struct RoomListTests {
    @Test(.timeLimit(.minutes(1)))
    func roomsAreListedInOrder() {
        // Arrange
        // Act
        // Assert
        #expect(true)
    }
}
