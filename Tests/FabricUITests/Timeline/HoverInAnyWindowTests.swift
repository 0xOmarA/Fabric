import AppKit
import FabricComponents
import Testing

@testable import FabricUI

/// A message's hover, its bar and the unread banner's Mark as Read follow the pointer whether or not their window is
/// key, as Slack's do (K27 1127-123406-c11e: with the conversation's window no longer key, 14 of 20 messages under a
/// resting pointer showed no bar; B-105: Mark as Read showed no face in a window behind another).
@MainActor
struct HoverInAnyWindowTests {
    /// Every tracking area of the row, the bar and Mark as Read listens in any window state.
    @Test func rowsTheBarAndMarkAsReadListenInAnyWindow() throws {
        // Arrange
        let row = TimelineRowView(frame: NSRect(x: 0, y: 0, width: 400, height: 40))
        let bar = TimelineHoverBar()
        bar.frame = NSRect(x: 0, y: 0, width: 300, height: TimelineHoverBar.height)
        let banner = UnreadSinceBar()
        banner.frame = NSRect(x: 0, y: 0, width: 350, height: UnreadSinceBar.height)

        // Act
        row.updateTrackingAreas()
        bar.updateTrackingAreas()
        banner.markRead.frame = NSRect(x: 0, y: 0, width: 90, height: 20)
        banner.markRead.updateTrackingAreas()
        let areas = [("row", row.trackingAreas), ("bar", bar.trackingAreas), ("Mark as Read", banner.markRead.trackingAreas)]
        let keyOnly = areas.filter { _, list in list.isEmpty || list.contains { !$0.options.contains(.activeAlways) } }.map(\.0)

        // Assert
        #expect(keyOnly.isEmpty, "listening only in the key window, or not at all: \(keyOnly)")
    }

    /// A poll answer's hover face listens in any window state too, as the message around it does (N28F-6: with Fabric not
    /// key, the pointer over an answer showed no face while it did over the message).
    /// Mistake: the answer's tracking area left on `.activeInKeyWindow`.
    @Test func aPollAnswerListensInAnyWindow() {
        // Arrange
        let answer = PollOptionButton(frame: NSRect(x: 0, y: 0, width: 300, height: 32))

        // Act
        answer.updateTrackingAreas()
        let areas = answer.trackingAreas

        // Assert
        #expect(!areas.isEmpty && areas.allSatisfy { $0.options.contains(.activeAlways) }, "\(areas.map(\.options))")
    }
}
