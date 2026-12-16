import Testing

struct FooTests {
    /// Holds a multi-line string literal whose lines look like comments, braces and a test attribute.
    @Test func readsAMultiLineLiteral() {
        let source = """
            // not a comment
            @Test func testLiteral() {
            // also not a comment
            """

        // @Test func testInAComment() {}
        let lines = source.split(separator: "\n").count

        #expect(lines == 3)
    }
}
