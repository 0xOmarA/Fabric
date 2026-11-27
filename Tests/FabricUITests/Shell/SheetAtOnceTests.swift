import AppKit
import FabricComponents
import FabricUI
import Foundation
import Testing

/// A sheet that presents at once (the details panel; DECISIONS Motion rule 2, B-11): over the main window it shows in the
/// turn it is asked for, its dim over the whole window with it, and leaves the same way. Each test names the mistake it
/// fails on.
@MainActor
@Suite(.serialized)
struct SheetAtOnceTests {
    /// Mistake: the sheet handed to AppKit's sheet, which fades in over about 110 ms (or, told not to animate, waits as
    /// long off screen); its dim missing, under the toolbar only, or left behind; the window taking presses while the
    /// sheet is up; the window not reading it as its attached sheet (so its menus and shortcuts answer under it); or its
    /// end heard other than once with its response.
    @Test func theSheetAndItsDimComeAndGoInTheTurnTheyAreAskedFor() throws {
        // Arrange
        let shell = ShellWindow(size: NSSize(width: 1_000, height: 700), movementLog: nil)
        shell.isReleasedWhenClosed = false
        shell.orderFront(nil)
        let sheet = SheetWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        sheet.presentsAtOnce = true
        var answers: [NSApplication.ModalResponse] = []
        let frameView = try #require(shell.frameView)
        let scrims = { frameView.subviews.filter { $0 is ModalScrimView } }

        // Act
        sheet.begin(on: shell) { answers.append($0) }
        let shown = (
            visible: sheet.isVisible, attached: shell.attachedSheet === sheet, child: shell.childWindows?.contains { $0 === sheet } == true,
            dim: scrims().count, dimCovers: scrims().first?.frame == frameView.bounds, under: shell.isUnderSheet,
            role: sheet.accessibilityRole(), top: sheet.frame.maxY, toolbarFoot: shell.frame.minY + shell.contentLayoutRect.maxY
        )
        let press = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 50, y: 50), modifierFlags: [], timestamp: 0, windowNumber: shell.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        let probe = PressProbe(frame: shell.contentView?.bounds ?? .zero)
        shell.contentView?.addSubview(probe, positioned: .below, relativeTo: nil)
        shell.sendEvent(press)
        let pressedUnder = probe.presses
        shell.endSheet(sheet, returnCode: .OK)
        let ended = (visible: sheet.isVisible, attached: shell.attachedSheet, dim: scrims().count, answers: answers)
        shell.endSheet(sheet, returnCode: .cancel)
        shell.close()

        // Assert
        #expect(shown.visible && shown.attached && shown.child && shown.under, "\(shown)")
        #expect(shown.dim == 1 && shown.dimCovers, "\(shown)")
        #expect(shown.role == .sheet)
        #expect(shown.top == shown.toolbarFoot, "\(shown)")
        #expect(pressedUnder == 0)
        #expect(!ended.visible && ended.attached == nil && ended.dim == 0, "\(ended)")
        #expect(ended.answers == [.OK] && answers == [.OK])
    }

    /// A sheet that does not present at once stays AppKit's: it never becomes the window's child.
    /// Mistake: every sheet shown as a child window, so confirmations lose AppKit's sheet behaviour.
    @Test func anOrdinarySheetStaysAppKits() throws {
        // Arrange
        let shell = ShellWindow(size: NSSize(width: 800, height: 600), movementLog: nil)
        shell.isReleasedWhenClosed = false
        let sheet = SheetWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false

        // Act
        sheet.begin(on: shell)
        let child = shell.childWindows?.contains { $0 === sheet } == true
        let dim = shell.frameView?.subviews.contains { $0 is ModalScrimView } == true
        shell.endSheet(sheet)
        shell.close()

        // Assert
        #expect(!child)
        #expect(!dim)
    }

    /// A view that counts the presses it receives.
    final class PressProbe: NSView {
        /// The presses received.
        private(set) var presses = 0

        /// Counts a press.
        override func mouseDown(with event: NSEvent) {
            presses += 1
        }
    }
}
