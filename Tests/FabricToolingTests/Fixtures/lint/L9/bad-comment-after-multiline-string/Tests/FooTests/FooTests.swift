import Testing

struct FooTests {
    @Test func readsAMultiLineLiteral() {
        // Arrange
        let source = """
            // not a comment
            """

        // Act
        let lines = source.split(separator: "\n").count
        // a real extra comment

        // Assert
        #expect(lines == 1)
    }
}
