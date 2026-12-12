import AppKit
import FabricComponents
@testable import FabricUI
import Testing

/// The Join All question's title (DESIGN 3.16.3, A104).
@MainActor
struct JoinAllQuestionCardTests {
    /// A narrow space page keeps Cancel and Join reachable, even with more names than fit.
    @Test func shortPageScrollsTheRoomNamesInsideTheCard() throws {
        let rooms = (1...14).map { DirectoryPointerTests.child("room\($0)", joined: false) }
        let card = JoinAllQuestionCard(stage: .asking(JoinAllQuestion(rooms: rooms, asking: [])), spaceName: "Community events and tours")
        let size = NSSize(width: 402, height: 394)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = try #require(window.contentView)
        SpaceJoinAllLayout.present(card: card, on: NSView(), in: root)
        window.layoutIfNeeded()
        let join = try #require(card.joinButton)
        let list = try #require(card.list)
        #expect(root.bounds.insetBy(dx: 15, dy: 15).contains(card.frame))
        #expect(card.bounds.contains(join.convert(join.bounds, to: card)))
        let document = try #require(list.documentView)
        #expect(list.bounds.height >= 32 && list.bounds.height < document.bounds.height)
        window.setContentSize(NSSize(width: 804, height: 720))
        window.layoutIfNeeded()
        #expect(card.bounds.width == SpaceJoinAllLayout.width)
        #expect(list.bounds.height >= SpaceJoinAllLayout.listHeight)
    }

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
