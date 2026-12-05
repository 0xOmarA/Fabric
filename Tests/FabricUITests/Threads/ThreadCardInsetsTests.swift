import AppKit
import FabricComponents
import FabricUI
import Testing

/// The thread card's insets as Slack's thread pane has them (the reference Slack, 2026-12-05): its header pads "Thread"
/// 16 pt in (`p-flexpane_header`), where the conversation's header pads its title 18, and its message input sits on the
/// messages' 16 pt gutter (`c-wysiwyg_container`), where the conversation's sits 20 pt in.
@MainActor
struct ThreadCardInsetsTests {
    /// The thread header's title stands 16 pt in.
    @Test func threadTitleStandsSixteenPointsIn() {
        // Arrange
        let header = ThreadCardHeader()
        header.frame = CGRect(x: 0, y: 0, width: 400, height: ThreadCardHeader.height)

        // Act
        header.layoutSubtreeIfNeeded()

        // Assert
        #expect(header.title.frame.minX == 16)
    }

    /// A composer on the thread card's inset puts its box on the gutter, 16 pt from either side, where the conversation's
    /// is 20 pt in; the new-line hint still ends where Send does.
    @Test func threadComposerBoxStandsOnTheGutter() throws {
        // Arrange
        let conversationFixture = ComposerControllerFixture()
        let threadFixture = ComposerControllerFixture()
        let conversation = ComposerSurfaceTests.surface(conversationFixture, width: 400)
        let thread = ComposerSurfaceTests.surface(threadFixture, width: 400)

        // Act
        thread.sideInset = ThreadCardTokens.composerInset
        threadFixture.controller.textView.insertText("hello", replacementRange: NSRange(location: 0, length: 0))
        ComposerSurfaceTests.lay(thread)
        let box = thread.glassContainer.frame
        let hint = thread.returnHint.frame.offsetBy(dx: thread.strip.frame.minX, dy: thread.strip.frame.minY)
        let sendEnd = box.minX + thread.sendButton.frame.maxX

        // Assert
        #expect(conversation.glassContainer.frame.minX == 20 && conversation.glassContainer.frame.width == 360)
        #expect(box.minX == 16 && box.width == 368, "\(box)")
        #expect(!thread.returnHint.isHidden)
        #expect(abs(hint.maxX - ComposerLayout.labelPadding - (sendEnd - 0.5)) < 0.5, "\(hint) \(sendEnd)")
    }
}
