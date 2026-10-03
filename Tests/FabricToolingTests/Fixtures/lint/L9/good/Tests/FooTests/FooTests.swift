import Testing

struct FooTests {
    /// Reads a value; the URL literal holds slashes that are not comments.
    @Test("display name") func returnsOneWhenAsked() {
        // Arrange
        let url = "https://example.test/a"

        // Act
        let value = url.count

        // Assert
        #expect(value == 22)
    }

    @Test(arguments: [1, 2])
    func doublesItsArgument(_ value: Int) {
        // Arrange
        let closure = { (x: Int) in x * 2 }

        // Act
        let doubled = closure(value)

        // Assert
        #expect(doubled == value * 2)
    }
}
