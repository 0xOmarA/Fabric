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

    /// A prompt over the details sheet (a sheet over a sheet) shows at once as that sheet's child, which reads it as its
    /// attached sheet and takes no press meanwhile, and leaves once with its response (B11, 2026-11-28: an AppKit sheet
    /// begun on the details sheet as the question before was ending stayed off screen, so a two-step question's second
    /// step never showed).
    /// Mistake: the inner sheet handed to AppKit's sheet; the outer sheet not reading it as attached; or its end lost.
    @Test func aSheetOverASheetComesAndGoesInTheTurnItIsAskedFor() throws {
        // Arrange
        let shell = ShellWindow(size: NSSize(width: 1_000, height: 700), movementLog: nil)
        shell.isReleasedWhenClosed = false
        let details = SheetWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        details.isReleasedWhenClosed = false
        details.presentsAtOnce = true
        details.begin(on: shell)
        let prompt = SheetWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        prompt.isReleasedWhenClosed = false
        prompt.presentsAtOnce = true
        var answers: [NSApplication.ModalResponse] = []
        let probe = PressProbe(frame: details.contentView?.bounds ?? .zero)
        details.contentView?.addSubview(probe, positioned: .below, relativeTo: nil)

        // Act
        prompt.begin(on: details) { answers.append($0) }
        let shown = (
            visible: prompt.isVisible, attached: details.attachedSheet === prompt, child: details.childWindows?.contains { $0 === prompt } == true,
            role: prompt.accessibilityRole()
        )
        let press = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 50, y: 50), modifierFlags: [], timestamp: 0, windowNumber: details.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        details.sendEvent(press)
        let pressedUnder = probe.presses
        details.endSheet(prompt, returnCode: .OK)
        let ended = (visible: prompt.isVisible, attached: details.attachedSheet)
        details.endSheet(prompt, returnCode: .cancel)
        shell.endSheet(details)
        shell.close()

        // Assert
        #expect(shown.visible && shown.attached && shown.child, "\(shown)")
        #expect(shown.role == .sheet)
        #expect(pressedUnder == 0)
        #expect(!ended.visible && ended.attached == nil, "\(ended)")
        #expect(answers == [.OK])
    }

    /// A form over the details sheet (Add People, a sheet over a sheet) dims the details sheet under it while it shows, as
    /// the details sheet dims the main window and a prompt over it dims it: in dark the form's card and the details page
    /// are a few levels apart, so undimmed the form's edge is hard to find (C-430). The form stays AppKit's sheet.
    /// Mistake: the details sheet left at full strength under the form; the dim not covering it; or the dim left behind
    /// once the form ended.
    @Test func aFormOverASheetDimsTheSheetUnderIt() throws {
        // Arrange
        let shell = ShellWindow(size: NSSize(width: 1_000, height: 700), movementLog: nil)
        shell.isReleasedWhenClosed = false
        let details = SheetWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        details.isReleasedWhenClosed = false
        details.presentsAtOnce = true
        details.begin(on: shell)
        let form = SheetWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        form.isReleasedWhenClosed = false
        let page = try #require(details.contentView)
        let scrims = { page.subviews.filter { $0 is ModalScrimView } }

        // Act
        form.begin(on: details)
        let shown = (dim: scrims().count, covers: scrims().first?.frame == page.bounds, top: page.subviews.last is ModalScrimView,
                     child: details.childWindows?.contains { $0 === form } == true)
        details.endSheet(form)
        let ended = scrims().count
        shell.endSheet(details)
        shell.close()

        // Assert
        #expect(shown.dim == 1 && shown.covers && shown.top, "\(shown)")
        #expect(!shown.child)
        #expect(ended == 0)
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
