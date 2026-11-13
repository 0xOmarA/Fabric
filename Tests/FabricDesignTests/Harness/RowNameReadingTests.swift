import Testing

/// The renders read a room row's or a section header's name through one helper (`RenderedTranscript.named`), which fails
/// the test that asked whenever a row reads no name: a list of nameless rows is never "not empty, so fine".
@Suite
struct RowNameReadingTests {
    /// A list holding a row with no name records an issue for the test that read it (`withKnownIssue` itself fails
    /// when none is recorded, so a helper that let the empty name pass fails this test).
    @Test func aRowWithNoNameFailsTheTestThatReadsIt() {
        // Arrange
        let names = ["Design Review, 3 unread", " "]

        var read: [String] = []

        // Act
        withKnownIssue("a row that reads no name fails the test that read it") {
            read = RenderedTranscript.named(names, of: "list rows")
        }

        // Assert
        #expect(read == names)
    }

    /// Rows that all read a name pass through unchanged and record nothing.
    @Test func rowsWithNamesPassThrough() {
        // Arrange
        let names = ["Design Review, 3 unread", "Climbing Club"]

        // Act
        let read = RenderedTranscript.named(names, of: "list rows")

        // Assert
        #expect(read == names)
    }
}
