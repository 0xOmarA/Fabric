import AppKit
import FabricUI
import Testing

/// Slack's message box keys pressed in the real composer text view: what they do with a draft, and what they leave
/// alone in an empty box or with Return set to make new lines.
@MainActor
@Suite
struct SlackMessageBoxKeysTests {
    /// ⇧↑ selects from the caret to the start of the line and ⇧↓ from the caret to its end, sending and editing nothing.
    @Test func shiftArrowsSelectToTheEndsOfTheLine() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("hello there")

        keyboard.press(.up, [.shift])
        let towardStart = keyboard.view.selectedRange()
        keyboard.view.setSelectedRange(NSRange(location: 0, length: 0))
        keyboard.press(.down, [.shift])
        let towardEnd = keyboard.view.selectedRange()

        #expect(towardStart == NSRange(location: 0, length: 11))
        #expect(towardEnd == NSRange(location: 0, length: 11))
        #expect(keyboard.actions.sends.isEmpty && keyboard.actions.requests.isEmpty)
        #expect(keyboard.view.string == "hello there")
    }

    /// In an empty box ⇧↑ edits nothing, where ↑ asks to edit the last message.
    @Test func shiftUpInAnEmptyBoxDoesNotEditTheLastMessage() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        keyboard.press(.up, [.shift])
        let afterShiftUp = keyboard.actions.requests
        keyboard.press(.up)
        let afterUp = keyboard.actions.requests

        #expect(afterShiftUp.isEmpty)
        #expect(afterUp == ["editLast"])
    }

    /// ↑ in a box holding text moves the caret and edits nothing; once the text is deleted it asks to edit the last message.
    @Test func upEditsTheLastMessageOnlyFromAnEmptyBox() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("draft")

        keyboard.press(.up)
        let withText = keyboard.actions.requests
        keyboard.view.setSelectedRange(NSRange(location: 5, length: 0))
        keyboard.backspace(5)
        keyboard.press(.up)
        let empty = keyboard.actions.requests

        #expect(withText.isEmpty)
        #expect(empty == ["editLast"])
    }

    /// With Return set to make new lines, ⌘Return sends the draft and Return makes a line; from an empty box there is no
    /// text to send (the composer's send ignores an empty draft).
    @Test func commandReturnSendsWhenReturnMakesNewLines() {
        let keyboard = ComposerKeyboard(returnSetting: .returnInsertsNewline)
        defer { keyboard.close() }

        let tookFromEmpty = keyboard.shortcut("\r", keyCode: 36, [.command])
        let fromEmpty = keyboard.actions.sends
        keyboard.type("one")
        keyboard.press(.returnKey)
        let afterReturn = keyboard.actions.sends
        keyboard.type("two")
        let tookCommandReturn = keyboard.shortcut("\r", keyCode: 36, [.command])
        let afterCommandReturn = keyboard.actions.sends

        #expect(fromEmpty.filter { !$0.isEmpty }.isEmpty, "\(tookFromEmpty)")
        #expect(afterReturn == fromEmpty)
        #expect(tookCommandReturn && afterCommandReturn == fromEmpty + ["one\ntwo"])
    }
}
