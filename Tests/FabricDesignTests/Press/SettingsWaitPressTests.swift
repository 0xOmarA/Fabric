import AppKit
import FabricCore
import FabricPresentation
import FabricUI
import SwiftUI
import Testing

/// The Settings window's line while an operation's password sheet waits for a form in the main window (the fourth
/// audit's S-B1, the other way), in the window's own layout and pressed as VoiceOver presses it: the line says why
/// nothing asks yet, and Show Main Window brings the main window forward; once the sheet stops waiting the line goes.
@MainActor
@Suite(.serialized)
struct SettingsWaitPressTests {
    /// The line and its button show over the pane while the sheet waits, the button runs the window's Show Main Window,
    /// and the line goes when the sheet no longer waits.
    @Test func theWaitingLineShowsMainWindowAndGoesWhenTheSheetShows() {
        // Arrange
        DrawnTextReader.enable()
        var forward = 0
        let window = SettingsPressWindow(account: StoragePanePressTests.ava, pane: .privacyAndSecurity) { _ in AnyView(Text("Privacy & Security")) }
        window.settings.showMainWindow = { forward += 1 }
        let before = window.shows(SettingsCopy.authenticationWaitsForForm)

        // Act
        window.settings.setAuthenticationWaitsForForm(true)
        window.layout()
        let waiting = window.shows(SettingsCopy.authenticationWaitsForForm)
        let pressed = window.press(SettingsCopy.showMainWindow)
        window.settings.setAuthenticationWaitsForForm(false)
        window.layout()
        let after = window.shows(SettingsCopy.authenticationWaitsForForm)
        window.close()

        // Assert
        #expect(!before)
        #expect(waiting, "the window shows \(window.labels())")
        #expect(pressed)
        #expect(forward == 1)
        #expect(!after)
    }
}
