import FabricCore
import FabricStore
import FabricTestScratchTesting
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// M5: a mention is found by the person's user ID typed whole and by the ID's local part as a word, under the access
/// rules. The writer puts the pill's user ID in the indexed text beside the name it shows (text extraction on
/// `develop`); the reader matches the typed ID as a compound of its words in order.
@Suite(.scratchDirectory)
struct MentionMatchingTests {
    /// `@alice:fabric.test` finds the message mentioning Alice and not one that only holds the word "alice" or one
    /// mentioning Bob; `alice` finds both messages holding the word. Mistake caught: a typed user ID matched as its
    /// first word only, or not matched at all.
    @Test func aMentionIsFoundByTheFullUserIDAndByItsLocalPart() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("thanks Alice Chen @alice:fabric.test for the fix", daysAgo: 1)
        try fixture.add("alice in wonderland at the offsite", daysAgo: 2)
        try fixture.add("@bob:fabric.test reviewed the fix", daysAgo: 3)

        // Act
        let byID = try fixture.page(Q.words("@alice:fabric.test"), sort: .newest)
        let byLocalPart = try fixture.page(Q.words("alice"), sort: .newest)

        // Assert
        #expect(byID.texts == ["thanks Alice Chen @alice:fabric.test for the fix"])
        #expect(byLocalPart.texts == ["thanks Alice Chen @alice:fabric.test for the fix", "alice in wonderland at the offsite"])
    }

    /// The same mention in a conversation the person forgot is not shown: the access rules hold for a match by user ID
    /// as for any other. Mistake caught: a hit found by an identifier escaping the store's check.
    @Test func aMentionInAForgottenConversationIsNotShown() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let key = try fixture.add("thanks @alice:fabric.test", daysAgo: 1, room: ReaderFixture.other)
        try fixture.add("ping @alice:fabric.test", daysAgo: 2)
        let forgotten = try #require(try fixture.file.record(key)).event
        let authority = StoreRefuses([forgotten: .forgotten])

        // Act
        let page = try fixture.page(Q.words("@alice:fabric.test"), sort: .newest, authority: authority)

        // Assert
        #expect(page.texts == ["ping @alice:fabric.test"])
        #expect(page.withheld == [.forgotten: 1])
    }
}
