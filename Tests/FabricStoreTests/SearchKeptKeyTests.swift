import FabricCore
import FabricStore
import Testing

/// The key and version a `search_kept` row is stored under (DC 3.6 "search_kept"): rows written by eviction, by the
/// history batch path and by a redaction's deletion must agree on them across builds.
struct SearchKeptKeyTests {
    /// The key is the first 16 bytes of SHA-256 of the event ID's UTF-8 bytes, pinned to a fixed value. Fails if the
    /// derivation changed (a build with another key would no longer find, and so never delete, the rows an older build
    /// wrote, and a redacted evicted message would stay findable).
    @Test func keptKeyIsPinned() throws {
        // Arrange
        let event = try EventId("$kept:fabric.test")

        // Act
        let key = SearchModule.keptKey(of: event)

        // Assert
        #expect(key == [0x84, 0x4e, 0x13, 0x6f, 0x2d, 0x2a, 0x05, 0x46, 0x5c, 0x9d, 0x56, 0x76, 0xb2, 0x8c, 0xdf, 0xf1])
    }

    /// The stored version is the content version's first 16 bytes. Fails if it kept another part of the hash (the
    /// reader compares it with the record's version cut the same way).
    @Test func keptVersionIsTheFirstSixteenBytes() {
        // Arrange
        let version = (0..<32).map { UInt8($0) }

        // Act
        let kept = SearchModule.keptVersion(version)

        // Assert
        #expect(kept == Array(0..<16))
    }
}
