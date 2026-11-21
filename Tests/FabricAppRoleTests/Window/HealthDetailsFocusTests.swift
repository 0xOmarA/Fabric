import AppKit
import FabricComponents
import FabricAccount
import FabricAppRole
import FabricPresentation
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// A footer line's Details… card in the production window gives the keyboard back when it closes, as the Delete
/// Message modal does: a keyboard user who Tabs to Details…, reads the card and presses Escape is back on Details…, so
/// the next Tab goes on from the footer line and VoiceOver's cursor is not left on the window itself.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HealthDetailsFocusTests {
    /// Details… pressed from the keyboard gives the card the keyboard; Escape closes the card and Details… has the
    /// keyboard again.
    @Test func escapeInTheDetailsCardGivesTheKeyboardBackToDetails() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        let window = try #require(open.window.window as? ShellWindow)
        window.keyboardNavigation = { true }
        let footer = open.window.windowHealth.footer
        await board.report(.problem(.posterStalled), from: .poster, account: open.account.key)
        _ = await open.scene.rest()
        await open.scene.time.advance(by: DeliveryNoticeHold.settle)
        await open.scene.settle { footer.rows.contains { $0.button?.title == "Details…" } }
        open.window.shell.view.layoutSubtreeIfNeeded()
        let details = try #require(footer.rows.first { $0.button?.title == "Details…" }?.button)
        let escape = try #require(WindowFocusOrderTests.escape(in: window))

        // Act
        let took = window.makeFirstResponder(details)
        details.performClick(nil)
        let card = try #require(footer.detail)
        let whileOpen = window.firstResponder
        window.sendEvent(escape)
        let afterEscape = window.firstResponder
        let closed = footer.detail == nil && card.isClosed
        await open.close()

        // Assert
        #expect(took)
        #expect(whileOpen === card)
        #expect(closed)
        #expect(afterEscape === details, "\(String(describing: afterEscape))")
    }
}
