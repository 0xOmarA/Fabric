@testable import FabricTestDriver
import FabricTestTime
import Testing

/// The text searches every interface element offers (`TextNode`): the texts of an element and its descendants in
/// tree order, each once, and whether one of them shows a text.
@MainActor
struct NodeTextsTests {
    /// A tree whose texts repeat: the root shows "Inbox" twice, its first child "Send" and "Inbox" again, its second
    /// "Reply", and the first child's child "Send" and "Archive". The texts come in breadth-first order, each once, the
    /// root's own first, and a text below the depth asked for is left out.
    @Test func allTextsListsEachTextOnceInTreeOrderDownToTheDepthAskedFor() {
        // Arrange
        let deeper = TextTree(texts: ["Send", "Archive"], children: [])
        let root = TextTree(
            texts: ["Inbox", "Inbox"],
            children: [TextTree(texts: ["Send", "Inbox"], children: [deeper]), TextTree(texts: ["Reply"], children: [])])
        let deadline = Deadline.after(milliseconds: 1_000, on: TextTree.stoppedClock)

        // Act
        let all = root.allTexts(within: deadline)
        let shallow = root.allTexts(maxDepth: 1, within: deadline)

        // Assert
        #expect(all == ["Inbox", "Send", "Reply", "Archive"])
        #expect(shallow == ["Inbox", "Send", "Reply"])
        #expect(root.shows("Archive", within: deadline))
        #expect(!root.shows("Forward", within: deadline))
    }
}

/// An element of a tree a test builds: its own texts and its children, read at no cost.
private struct TextTree: TextNode {
    /// The texts the element shows.
    let texts: [String]
    /// The elements below it.
    let children: [TextTree]

    var ownTexts: [String] { texts }

    /// A clock that never moves, so no deadline over it passes while the test reads.
    static let stoppedClock: DeadlineClock = {
        let instant = ManualTimeSource().continuous.continuousInstant
        return DeadlineClock { instant }
    }()
}
