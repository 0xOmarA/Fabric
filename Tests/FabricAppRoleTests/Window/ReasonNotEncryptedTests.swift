import AppKit
import FabricAppRole
import FabricCore
import FabricStrings
import FabricUI
import Testing

/// The reason given when removing or banning someone travels in the person's membership event, which the server must
/// read, so it is never encrypted (DC 9.4's fifth named exception): in a conversation that is encrypted, or whose
/// encryption is not known yet, the reason field of Remove and Ban says so with a line under it.
@MainActor
@Suite
struct ReasonNotEncryptedTests {
    /// The line is there unless the conversation is known unencrypted.
    @Test func theLineFollowsTheConversationsEncryption() {
        // Arrange
        let cases: [DetailsEncryption?] = [.encrypted(historyShared: false), .encrypted(historyShared: true), .unknown, nil, .unencrypted]

        // Act
        let lines = cases.map(MainWindowController.reasonLine)

        // Assert
        let line = L10n.moderationReasonNotEncrypted()
        #expect(line == "The reason is not encrypted.")
        #expect(lines == [line, line, line, line, ""])
    }

    /// A question with a reason field and a line draws the line under the field, in `metaText`; a question without one
    /// draws none.
    @Test func theReasonSheetDrawsTheLineUnderItsField() throws {
        // Arrange
        let window = AccountSheetEndingTests.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        let line = L10n.moderationReasonNotEncrypted()

        // Act
        _ = prompts.askWithReason(
            Confirmation(message: "Remove Bob from this conversation?", detail: "They can join again.", confirmTitle: "Remove", destructive: true, fieldLine: line),
            on: window
        ) { _ in }
        let withLine = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        withLine.view.layoutSubtreeIfNeeded()
        let drawn = withLine.fieldLine
        let field = try #require(withLine.field)
        withLine.cancelButton?.performClick(nil)
        _ = prompts.askWithReason(
            Confirmation(message: "Unban Bob?", detail: "They can join again.", confirmTitle: "Unban"), on: window
        ) { _ in }
        let without = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        without.view.layoutSubtreeIfNeeded()

        // Assert
        #expect(drawn?.stringValue == line)
        if let drawn {
            let below = drawn.convert(drawn.bounds, to: nil).maxY <= field.convert(field.bounds, to: nil).minY
            #expect(below, "the line sits under the field")
        }
        #expect(without.fieldLine == nil)
    }
}
