import AppKit
import FabricUI
import Testing

/// The DMs header's "Unread" caption is part of its switch (B-117).
@MainActor
@Suite
struct UnreadCaptionTests {
    /// A press on the caption turns the switch on and sends its action once, as a click on the switch does; a second
    /// press turns it off again.
    @Test func pressingTheCaptionFlipsTheSwitch() {
        // Arrange
        let header = ListHeaderView(frame: NSRect(x: 0, y: 0, width: 260, height: 50))
        header.show(ListHeaderContent(title: "Direct messages", topic: nil, filter: nil, kind: .directMessages))
        let recorder = ActionRecorder()
        header.unreadSwitch.target = recorder
        header.unreadSwitch.action = #selector(ActionRecorder.record(_:))

        // Act
        header.pressCaption()
        let afterFirst = header.unreadSwitch.state
        header.pressCaption()
        let afterSecond = header.unreadSwitch.state

        // Assert
        #expect(afterFirst == .on && afterSecond == .off)
        #expect(recorder.count == 2)
    }

    /// Counts the switch's actions.
    private final class ActionRecorder: NSObject {
        /// How many actions arrived.
        private(set) var count = 0

        /// One action.
        @objc func record(_ sender: Any?) { count += 1 }
    }
}
