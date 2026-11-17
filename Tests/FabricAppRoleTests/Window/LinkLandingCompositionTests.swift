import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRichText
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Landing on a message through a link (the owner's report of 2026-11-17), in the production window on the window's
/// manual clock: the message lands in view and flashes for one second, then the row shows nothing of it; a second
/// activation of the same link flashes again; a click on the row during the second neither ends the flash early nor
/// keeps it. Go › Back returns to the row the person was reading, at the same offset, also when the link was in the same
/// conversation; Go › Forward lands on the linked message again, with its flash. All IDs are made up on fabric.test.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LinkLandingCompositionTests {
    /// The link to message 3 of conversation 0, far back in its 40 messages.
    static let farBack = "https://matrix.to/#/!room0:fabric.test/$m0-3:fabric.test"
    /// That message.
    static let target = try! EventId("$m0-3:fabric.test")

    @Test func aLinkLandsAndFlashesForOneSecondThenShowsNothingAndFlashesAgainOnTheNextPress() async throws {
        // Arrange
        let time = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: time)
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[1])

        // Act
        controller.pane.navigate(DestinationParser.resolve(Self.farBack, in: open.account.key))
        await open.scene.settle { Self.row(of: Self.target, in: controller)?.jumpFlash == .flashing }
        let view = try #require(Self.row(of: Self.target, in: controller))
        let landed = (open.session.shownRoom, view.jumpFlash, view.jumpTintColour != nil, view.showsJumpBar)
        let flash = try #require(controller.timeline.searchJump?.flash)
        let now = TimeSourceInstantClock(time.timeSource).now()
        await time.advance(by: now.duration(to: flash.upperBound) - .milliseconds(1))
        view.mouseDown(with: try Self.click(in: view, of: try #require(controller.window)))
        let almost = view.jumpFlash
        await time.advance(by: .milliseconds(1))
        await open.scene.settle { controller.timeline.searchJump?.phase == .ended }
        let gone = (view.jumpFlash, view.jumpTintColour, view.showsJumpBar)
        controller.pane.navigate(DestinationParser.resolve(Self.farBack, in: open.account.key))
        await open.scene.settle { Self.row(of: Self.target, in: controller)?.jumpFlash == .flashing }
        let again = Self.row(of: Self.target, in: controller)?.jumpFlash
        await open.close()

        // Assert
        #expect(landed.0 == open.rooms[0])
        #expect(landed.1 == .flashing && landed.2 && landed.3)
        #expect(flash.lowerBound.duration(to: flash.upperBound) == .seconds(1))
        #expect(almost == .flashing, "a click during the second does not end the flash")
        #expect(gone.0 == .ended && gone.1 == nil && !gone.2, "after its second the row shows nothing of the flash")
        #expect(again == .flashing)
    }

    @Test func backReturnsToTheRowBeingReadAtItsOffsetAndForwardLandsOnTheLinkAgain() async throws {
        // Arrange
        let time = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: time)
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        Self.scroll(controller, upBy: 260)
        let before = try #require(controller.timeline.readingPlace()?.anchors.first)

        // Act
        controller.pane.navigate(DestinationParser.resolve(Self.farBack, in: open.account.key))
        await open.scene.settle { Self.row(of: Self.target, in: controller)?.jumpFlash == .flashing }
        let atLink = Self.row(of: Self.target, in: controller) != nil
        controller.perform(.back)
        await open.scene.settle { controller.timeline.readingPlace()?.anchors.first?.row == before.row }
        let after = try #require(controller.timeline.readingPlace()?.anchors.first)
        let flashAfterBack = controller.timeline.searchJump
        controller.perform(.forward)
        await open.scene.settle { Self.row(of: Self.target, in: controller)?.jumpFlash == .flashing }
        let forward = Self.row(of: Self.target, in: controller)?.jumpFlash
        await open.close()

        // Assert
        #expect(atLink)
        #expect(after.row == before.row)
        #expect(abs(after.offset - before.offset) < 1, "\(after.offset) against \(before.offset)")
        #expect(flashAfterBack == nil, "Back flashes nothing")
        #expect(forward == .flashing)
    }

    /// The row view the timeline shows for `event`, if the table made one.
    static func row(of event: EventId, in controller: MainWindowController) -> TimelineRowView? {
        SearchNavigationTests.rowView(of: event, in: controller.timeline)
    }

    /// Scrolls the conversation `points` up from where it stands.
    static func scroll(_ controller: MainWindowController, upBy points: CGFloat) {
        let clip = controller.timeline.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: max(0, clip.bounds.minY - points)))
        controller.timeline.scrollView.reflectScrolledClipView(clip)
        controller.window?.layoutIfNeeded()
    }

    /// A left mouse-down in the middle of `view`, made for the view and never posted.
    static func click(in view: NSView, of window: NSWindow) throws -> NSEvent {
        let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let event = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        return event
    }
}
