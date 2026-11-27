import AppKit
import FabricPlatform
import Foundation
import Testing

/// The driver's `clicks` (DECISIONS.md, "Clicks in window checks"): a test copy whose in-app driver listens counts the
/// presses and releases of the left and right buttons, and the pointer's moves, it takes off its event queue, and answers
/// them as one line, so the acceptance driver knows whether a click or a move it sent arrived. Nothing is counted before the driver starts.
@MainActor
@Suite(.serialized)
struct SuiteClicksTests {
    /// A mouse event of `type` at the window's origin.
    static func event(_ type: NSEvent.EventType) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1))
    }

    /// Once counting started, each press and release of either button adds one to its own count, a move adds one to
    /// the moves with the cursor's place, and the command answers the counts for this process only.
    @Test func pressesAndReleasesAreCountedAndAnswered() throws {
        // Arrange
        SuiteClicks.start()
        let before = SuiteClicks.counts
        let pid = getpid()
        let events = try [NSEvent.EventType.leftMouseDown, .leftMouseUp, .leftMouseDown, .rightMouseDown, .rightMouseUp, .mouseMoved].map(Self.event)

        // Act
        events.forEach(SuiteClicks.count)
        let answer = SuiteDriverCommands.answer(["clicks", "\(pid)"], pid: pid) { NSApplication.shared }.answer
        let refused = SuiteDriverCommands.answer(["clicks", "\(pid + 1)"], pid: pid) { NSApplication.shared }.answer

        // Assert
        let after = SuiteClicks.counts
        #expect(after.leftDown == before.leftDown + 2)
        #expect(after.leftUp == before.leftUp + 1)
        #expect(after.rightDown == before.rightDown + 1)
        #expect(after.rightUp == before.rightUp + 1)
        #expect(after.moved == before.moved + 1)
        #expect(after.movedX == Int(NSEvent.mouseLocation.x.rounded()) && after.movedY == Int(NSEvent.mouseLocation.y.rounded()))
        #expect(answer.status == 0)
        #expect(answer.out == "left-down \(after.leftDown) left-up \(after.leftUp) right-down \(after.rightDown) right-up \(after.rightUp) moved \(after.moved) moved-x \(after.movedX) moved-y \(after.movedY)\n")
        #expect(refused.status == 64)
    }
}
