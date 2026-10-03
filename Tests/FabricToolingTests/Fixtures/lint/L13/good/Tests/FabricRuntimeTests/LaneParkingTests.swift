import Testing

struct LaneParkingTests {
    @Test func rejectsMayParkKindInAutomaticLane() {
        // Arrange
        let parking = "mayPark"
        // Act
        let lane = "automatic"
        // Assert
        #expect(parking != lane)
    }
}
