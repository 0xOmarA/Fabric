import AppKit
import FabricStrings
import FabricUI
import Testing

/// The composer's questions (ES 1.8.6 rules 7 and 10) carry their localised texts, the confirming button first.
@MainActor
@Suite
struct ComposerAlertsTests {
    /// The unknown-command question names the command; the send-as-file question offers to send a file.
    @Test func questionsNameTheirSubjectAndConfirmFirst() {
        // Arrange
        let name = "frobnicate"

        // Act
        let unknown = ComposerAlerts.unknownCommandAlert(name)
        let file = ComposerAlerts.sendAsFileAlert()

        // Assert
        #expect(unknown.messageText == L10n.composerUnknownCommandTitle(command: name))
        #expect(unknown.messageText.contains(name))
        #expect(unknown.buttons.map(\.title) == [L10n.composerSendAsText(), L10n.composerCancel()])
        #expect(file.buttons.map(\.title) == [L10n.composerSendAsFile(), L10n.composerCancel()])
    }

    /// The composer reports a caret rectangle once laid out in a window, at the caret's line. The two lines are one
    /// committed insertion: the caret's place, not the typing, is the subject.
    @Test func caretRectFollowsTheCaret() throws {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let harness = ComposerHarness()
        window.contentView = harness.view
        harness.commit("one\ntwo")

        // Act
        let end = try #require(harness.view.caretRect())
        harness.view.setSelectedRange(NSRange(location: 0, length: 0))
        let start = try #require(harness.view.caretRect())

        // Assert
        #expect(end.minY > start.minY)
        #expect(end.minX > start.minX)
    }
}
