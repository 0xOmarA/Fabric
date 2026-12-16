import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import Testing

@testable import FabricUI

/// Escape closes Settings, as Slack's Escape closes Preferences, but not while a sheet is over it (C-183).
@MainActor
struct SettingsEscapeTests {
    /// A Settings window wired as the app wires it, never shown, and whether it has closed.
    @MainActor
    private final class Fixture {
        let window: SheetWindow
        let modal: SettingsModalController
        private(set) var closed = false
        private var observation: NotificationObservation?

        init() {
            let model = SettingsModel()
            let columns = SettingsColumnsController(model: model, content: SettingsColumnContent { _ in .line("") }, addAccount: {})
            modal = SettingsModalController(columns: columns) {}
            window = SheetWindow(contentViewController: modal)
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.centeredSize = CGSize(width: SettingsWindowMetrics.windowWidth, height: SettingsWindowMetrics.windowHeight)
            modal.followSheets(of: window)
            window.canClose = { [weak modal] in modal?.sheetIsOver != true }
            observation = NotificationObservation(center: .default, names: [NSWindow.willCloseNotification], object: window, delivery: .duringPost) {
                [weak self] in self?.closed = true
            }
        }

        /// Escape, with `modifiers` held, as it reaches the window when no control takes it.
        func escape(_ modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
            window.keyDown(with: event)
        }

        /// A sheet's begin or end notice, as AppKit posts it on the window.
        func sheet(_ name: Notification.Name) {
            NotificationCenter.default.post(name: name, object: window)
        }
    }

    /// Escape closes Settings.
    @Test func escapeClosesSettings() throws {
        // Arrange
        let fixture = Fixture()

        // Act
        try fixture.escape()

        // Assert
        #expect(fixture.closed)
    }

    /// Escape leaves Settings up while a sheet is over it, and closes it once the sheet has ended.
    @Test func escapeWaitsForTheSheetOverSettings() throws {
        // Arrange
        let fixture = Fixture()
        fixture.sheet(NSWindow.willBeginSheetNotification)

        // Act
        try fixture.escape()
        let closedUnderSheet = fixture.closed
        fixture.sheet(NSWindow.didEndSheetNotification)
        try fixture.escape()

        // Assert
        #expect(!closedUnderSheet)
        #expect(fixture.closed)
    }

    /// Escape with a modifier held is not a close.
    @Test func modifiedEscapeIsNotAClose() throws {
        // Arrange
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))

        // Act
        let closes = SheetWindow.isPlainEscape(event)

        // Assert
        #expect(!closes)
    }
}
