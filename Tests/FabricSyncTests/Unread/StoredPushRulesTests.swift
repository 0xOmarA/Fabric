import FabricCore
import FabricSync
import Testing

/// A shared decoder must track the snapshot each caller actually read.
struct StoredPushRulesTests {
    @Test func changesFallbackAndOlderSnapshotsUseTheirOwnBytes() throws {
        // Arrange
        let me = try UserId("@main:example.org")
        let cache = StoredPushRules()
        let quiet = Array(#"{"global":{"room":[{"rule_id":"!one:example.org","default":false,"enabled":true,"actions":[]}]}}"#.utf8)
        let loud = Array(#"{"global":{"room":[{"rule_id":"!one:example.org","default":false,"enabled":true,"actions":["notify"]}]}}"#.utf8)

        // Act
        let first = cache.rules(for: me, bytes: quiet)
        let again = cache.rules(for: me, bytes: quiet)
        let changed = cache.rules(for: me, bytes: loud)
        let restored = cache.rules(for: me, bytes: quiet)
        let fallback = cache.rules(for: me, bytes: nil)
        let malformed = cache.rules(for: me, bytes: Array("{".utf8))
        let corrected = cache.rules(for: me, bytes: quiet)

        // Assert
        #expect(again == first)
        #expect(changed != first)
        #expect(restored == first)
        #expect(fallback != first)
        #expect(malformed == fallback)
        #expect(corrected == first)
    }

    @Test func theSameStoredBytesCanGiveTwoUsersDifferentDefaults() throws {
        // Arrange
        let first = try UserId("@one:example.org")
        let other = try UserId("@two:example.org")
        let cache = StoredPushRules()
        let bytes = Array(#"{"global":{}}"#.utf8)

        // Act
        let one = cache.rules(for: first, bytes: bytes)
        let two = cache.rules(for: other, bytes: bytes)
        let again = cache.rules(for: first, bytes: bytes)

        // Assert
        #expect(two != one)
        #expect(again == one)
    }
}
