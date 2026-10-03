import Testing

struct FooTests {
    @Test func returnsOneWhenAsked() {
        // Arrange
        let one = 1
        // Act the value is read
        let value = one
        // Assert
        #expect(value == 1)
    }
}
