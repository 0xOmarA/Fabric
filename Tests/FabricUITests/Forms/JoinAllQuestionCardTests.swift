import AppKit
@testable import FabricUI
import Testing

/// The Join All question's title (DESIGN 3.16.3, A104).
@MainActor
struct JoinAllQuestionCardTests {
    /// A space name too long for the question's two lines ends the title in "…", never in a cut that reads as a finished
    /// sentence about another space.
    @Test func aLongSpaceNameEndsTheQuestionInAnEllipsis() throws {
        // Arrange
        let rooms = (1...10).map { DirectoryPointerTests.child("room\($0)", joined: false) }
        let space = "Paper workshop 01 and the expanded catalogue for typeset samples"

        // Act
        let card = JoinAllQuestionCard(stage: .asking(JoinAllQuestion(rooms: rooms, asking: [])), spaceName: space)
        let title = try #require(card.titleLabel)

        // Assert
        #expect(title.stringValue.hasSuffix("?"))
        #expect(title.maximumNumberOfLines == 2)
        #expect(title.cell?.truncatesLastVisibleLine == true)
    }
}
