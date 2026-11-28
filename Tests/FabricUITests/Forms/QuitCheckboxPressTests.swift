import AppKit
@testable import FabricUI
import Testing

/// B-17: the Quit dialog's "Don't ask again" checkbox is one control: a press anywhere on the square, the gap or the
/// words holds the square without turning it, a release inside turns it once, a press dragged off and released turns
/// nothing, and the hand shows over every part.
@MainActor
@Suite
struct QuitCheckboxPressTests {
    /// Down on the words holds; up turns; down on the gap, a drag off and up turns nothing; the hand is over all of it.
    @Test func theWholeCheckboxTurnsOnReleaseInsideOnly() throws {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 80), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let checkbox = QuitCheckbox(title: "Don’t ask again")
        checkbox.translatesAutoresizingMaskIntoConstraints = true
        window.contentView?.addSubview(checkbox)
        checkbox.frame = NSRect(x: 20, y: 20, width: 240, height: 20)
        window.contentView?.layoutSubtreeIfNeeded()
        var turns = 0
        checkbox.onToggle = { turns += 1 }
        let words = checkbox.convert(NSPoint(x: checkbox.words.frame.midX, y: checkbox.words.frame.midY), to: nil)
        let gap = checkbox.convert(NSPoint(x: checkbox.box.frame.maxX + 4, y: checkbox.box.frame.midY), to: nil)
        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        }

        // Act
        let targets = [words, gap].map { window.contentView?.hitTest($0) === checkbox }
        let hands = [words, gap].map { checkbox.pointerHand.shape(at: $0) }
        checkbox.mouseDown(with: try event(.leftMouseDown, words))
        let held = (checkbox.isHeld, checkbox.isOn, turns)
        checkbox.mouseUp(with: try event(.leftMouseUp, words))
        let released = (checkbox.isHeld, checkbox.isOn, turns)
        checkbox.mouseDown(with: try event(.leftMouseDown, gap))
        checkbox.mouseDragged(with: try event(.leftMouseDragged, NSPoint(x: 300, y: 70)))
        checkbox.mouseUp(with: try event(.leftMouseUp, gap))
        let cancelled = (checkbox.isOn, turns)
        window.close()

        // Assert
        #expect(targets == [true, true], "the words and the gap are the control's: \(targets)")
        #expect(hands == [.pointingHand, .pointingHand], "\(hands)")
        #expect(held == (true, false, 0), "a press only holds: \(held)")
        #expect(released == (false, true, 1), "the release inside turns it once: \(released)")
        #expect(cancelled == (true, 1), "a press dragged off turns nothing: \(cancelled)")
    }
}
