import AppKit
import FabricCore
import Testing
@testable import FabricUI

/// The shell measures and logs the grab point without running AppKit's drag loop.
@MainActor
struct WindowMovementLogTests {
    /// AppKit's global coordinates grow upward, even on a display above or to the left of the primary one.
    @Test func offsetFollowsTheTopLeftAcrossDisplays() {
        // Arrange
        let frame = CGRect(x: -900, y: 120, width: 800, height: 600)
        let pointer = CGPoint(x: -850, y: 702)
        let dx: CGFloat = 1500
        let dy: CGFloat = -190

        // Act
        let first = WindowMovementLog.offset(pointer: pointer, from: frame)
        let second = WindowMovementLog.offset(pointer: CGPoint(x: pointer.x + dx, y: pointer.y + dy), from: frame.offsetBy(dx: dx, dy: dy))

        // Assert
        #expect(first == CGPoint(x: 50, y: 18))
        #expect(second == first)
    }

    #if DEBUG
        /// Frame requests keep their old geometry, argument and move state, then still reach AppKit.
        @Test func frameSettersTraceTheirRequestsDuringAMove() async {
            // Arrange
            let movement = WindowMovementLog(pointer: { .zero }, now: { .zero }, leftButtonDown: { false })
            let window = Self.window(movement)
            let original = window.frame
            let size = original.size
            let topLeft = CGPoint(x: 30, y: 40 + size.height)

            // Act
            let lines = await LogTap.listen { tap in
                NotificationCenter.default.post(name: NSWindow.willMoveNotification, object: window)
                window.setFrame(CGRect(x: 10, y: 20, width: size.width, height: size.height), display: false)
                window.setFrame(CGRect(x: 20, y: 30, width: size.width, height: size.height), display: false, animate: false)
                window.setFrameTopLeftPoint(topLeft)
                window.setFrameOrigin(CGPoint(x: 40, y: 50))
                movement.finishIfReleased()
                window.setFrameOrigin(CGPoint(x: 50, y: 60))
                return Self.lines(in: tap, for: window)
            }

            // Assert
            let id = window.windowNumber
            let old = "\(Double(original.minX)),\(Double(original.minY)),\(Double(size.width)),\(Double(size.height))"
            let dimensions = "\(Double(size.width)),\(Double(size.height))"
            #expect(lines.contains("setFrame window=\(id) moving=1 old=\(old) requested=10.0,20.0,\(dimensions)"))
            #expect(lines.contains("setFrameAnimate window=\(id) moving=1 old=10.0,20.0,\(dimensions) requested=20.0,30.0,\(dimensions)"))
            #expect(lines.contains("setFrameTopLeftPoint window=\(id) moving=1 old=20.0,30.0,\(dimensions) requested=30.0,40.0,\(dimensions)"))
            #expect(lines.contains("setFrameOrigin window=\(id) moving=1 old=30.0,40.0,\(dimensions) requested=40.0,50.0,\(dimensions)"))
            #expect(lines.contains("setFrameOrigin window=\(id) moving=0 old=40.0,50.0,\(dimensions) requested=50.0,60.0,\(dimensions)"))
            #expect(window.frame.origin == CGPoint(x: 50, y: 60))
            window.close()
        }

        /// A burst of notifications leaves the begin, first, due and final samples, and never writes window text.
        @Test func moveSamplesAndBoundariesUseOnlyFixedWordsAndNumbers() async {
            // Arrange
            var time: Duration = .zero
            var pressed = true
            let movement = WindowMovementLog(pointer: { CGPoint(x: -500, y: 800) }, now: { time }, leftButtonDown: { pressed })
            let window = Self.window(movement)
            window.title = "Private window title"
            let center = NotificationCenter.default

            // Act
            let lines = await LogTap.listen { tap in
                center.post(name: NSWindow.willMoveNotification, object: window)
                center.post(name: NSWindow.didMoveNotification, object: window)
                time = .milliseconds(50)
                center.post(name: NSWindow.didMoveNotification, object: window)
                center.post(name: NSWindow.didChangeScreenNotification, object: window)
                center.post(name: NSWindow.didChangeBackingPropertiesNotification, object: window)
                time = .milliseconds(100)
                center.post(name: NSWindow.didMoveNotification, object: window)
                window.setFrameOrigin(CGPoint(x: 20, y: 30))
                movement.finishIfReleased()
                pressed = false
                movement.finishIfReleased()
                center.post(name: NSWindow.didMoveNotification, object: window)
                return Self.lines(in: tap, for: window)
            }

            // Assert
            let kinds = lines.compactMap { $0.split(separator: " ").first }
            #expect(kinds.filter { $0 == "begin" || $0 == "move" || $0 == "end" } == ["begin", "move", "move", "end"])
            #expect(kinds.contains("screen") && kinds.contains("screenTiming") && kinds.contains("backing") && kinds.contains("setFrameOrigin"))
            let number = #"-?\d+(?:\.\d+)?(?:e[+-]?\d+)?"#
            let pair = "\(number),\(number)"
            let rect = "\(pair),\(pair)"
            let display = "\(rect),\(number)"
            let frameRequest = "(?:setFrame|setFrameAnimate|setFrameOrigin|setFrameTopLeftPoint) window=\(number) moving=[01] old=\(rect) requested=\(rect)"
            let sample = "(?:begin|move|end) window=\(number) frame=\(rect) offset=\(pair)"
            let boundary = "(?:screen|backing) window=\(number) old=\(rect) new=\(rect) oldScreen=\(display) newScreen=\(display) scale=\(pair) mouse=\(pair) offset=\(pair)"
            let timing = "screenTiming window=\(number) turnMs=\(number) awakeMs=\(number)"
            let pattern = "^(?:\(frameRequest)|\(sample)|\(boundary)|\(timing))$"
            #expect(lines.allSatisfy { $0.range(of: pattern, options: .regularExpression) != nil }, "\(lines)")
            window.close()
        }

        /// An instrumented shell that never goes on screen.
        private static func window(_ movement: WindowMovementLog) -> ShellWindow {
            let window = ShellWindow(size: ShellWindow.minimumSize, movementLog: movement)
            window.isReleasedWhenClosed = false
            return window
        }

        /// The notice-level lines emitted for this window, with hidden values visible to the test.
        private static func lines(in tap: LogTap, for window: NSWindow) -> [String] {
            let id = " window=\(window.windowNumber) "
            let records = tap.records.filter { $0.category == .windowMove && $0.text.contains(id) }
            #expect(records.allSatisfy { $0.level == .notice && $0.text == $0.publicText })
            return records.map(\.text)
        }
    #endif
}
