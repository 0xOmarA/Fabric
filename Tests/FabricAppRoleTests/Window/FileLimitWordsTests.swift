import FabricAppRole
import FabricMedia
import Testing

/// Ledger V2N-10: the over-limit line read "This file is larger than your server accepts (25.2 MB)": the bracketed size
/// read as the file's, and a 24 MiB limit printed in decimal units. The line names the limit as the limit, in the
/// server's own units.
@Suite
struct FileLimitWordsTests {
    /// A 24 MiB limit is "the 24 MB your server accepts".
    @Test func theLimitIsNamedAsTheLimit() {
        // Arrange
        let limit: Int64 = 25_165_824

        // Act
        let words = AppCopy.fileNotSent(.tooLarge(limit: limit))

        // Assert
        #expect(words == "This file is larger than the 24 MB your server accepts.")
    }
}
