import Testing

struct FooTests {
    /// Holds a multi-line string literal whose lines look like comments, braces and a test attribute.
    @Test func readsAMultiLineLiteral() {
        // Arrange
        let source = """
            // not a comment
            @Test func inner() {
            // also not a comment
            """

        // Act
        let lines = source.split(separator: "\n").count

        // Assert
        #expect(lines == 3)
    }
}
