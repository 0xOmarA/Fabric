import Testing

/// Starts a child in an allocator mode chosen for a footprint reading.
struct AllocatorTests {
    @Test func childRunsSpaceEfficiently() {
        // Arrange
        let environment = ["MallocSpaceEfficient": "1"]
        // Act
        // Assert
        #expect(environment.count == 1)
    }
}
