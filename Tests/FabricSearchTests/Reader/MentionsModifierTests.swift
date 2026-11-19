import FabricCore
import FabricStore
import FabricTestScratchTesting
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// `mentions:` (Q, M5): the index holds a mention pill's user ID in the text beside the name it shows, so the modifier
/// is the phrase of that ID's words and needs no field of its own.
@Suite(.scratchDirectory)
struct MentionsModifierTests {
    /// `mentions:@alice:fabric.test` lists the message whose pill names Alice, beside the typed words, and not one that
    /// only holds the word "alice" or mentions Bob. Mistake caught: the modifier refused (unsupported), or matched by
    /// the ID's local part alone.
    @Test func mentionsFindsThePillsOfThePerson() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let alice = TestIDs.user("@alice:fabric.test")
        try fixture.add("budget review thanks Alice Chen @alice:fabric.test", daysAgo: 1)
        try fixture.add("budget alice in wonderland", daysAgo: 2)
        try fixture.add("budget @bob:fabric.test reviewed it", daysAgo: 3)
        try fixture.add("lunch with Alice Chen @alice:fabric.test", daysAgo: 4)

        // Act
        let page = try fixture.page(Q.all(Q.require(.term("budget", beginning: false)), Q.require(.mentions(alice))), sort: .newest)
        let alone = try fixture.page(Q.all(Q.require(.mentions(alice))), sort: .newest)

        // Assert
        #expect(page.texts == ["budget review thanks Alice Chen @alice:fabric.test"])
        #expect(alone.texts == ["budget review thanks Alice Chen @alice:fabric.test", "lunch with Alice Chen @alice:fabric.test"])
    }
}
