import Testing

struct FooTests {
    @Test func testReturnsOne() {
        // Arrange
        let one = 1
        // Act
        let value = one
        // Assert
        #expect(value == 1)
    }
}
