import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

/// Slack's editing keys in the message box of the real window, pressed as AppKit delivers them
/// (`SlackWindowKeysTests.press`): Select All, Undo and Redo act on the draft, and do nothing to it under a sheet.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SlackEditKeysTests {
    /// ⌘A selects the whole draft in the message box; under a sheet the draft's selection stays.
    @Test func commandASelectsTheWholeDraftOnlyInTheMessageBox() async throws {
        SlackWindowKeysTests.takers = []
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        let main = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        main.makeFirstResponder(composer)
        composer.insertText("select me", replacementRange: NSRange(location: NSNotFound, length: 0))
        let key = MenuKeyEquivalent("a", [.command])

        let underSheet = try await SlackWindowKeysTests.underSheet(of: open) { sheet in try SlackWindowKeysTests.press(key, in: sheet, open: open) }
        let afterSheet = composer.selectedRange()
        main.makeFirstResponder(composer)
        let fromBox = try SlackWindowKeysTests.press(key, in: main, open: open)
        let afterBox = composer.selectedRange()
        await open.close()

        #expect(afterSheet.length == 0, "\(underSheet) \(SlackWindowKeysTests.takers)")
        #expect(fromBox && afterBox == NSRange(location: 0, length: 9), "\(SlackWindowKeysTests.takers)")
    }

    /// ⌘Z takes back the last typing in the message box and ⇧⌘Z puts it back; under a sheet the draft stays as it is.
    @Test func commandZAndShiftCommandZUndoAndRedoTheDraftOnlyInTheMessageBox() async throws {
        SlackWindowKeysTests.takers = []
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        let main = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        main.makeFirstResponder(composer)
        composer.insertText("typed", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.breakUndoCoalescing()
        let undo = MenuKeyEquivalent("z", [.command])
        let redo = MenuKeyEquivalent("z", [.command, .shift])

        _ = try await SlackWindowKeysTests.underSheet(of: open) { sheet in try SlackWindowKeysTests.press(undo, in: sheet, open: open) }
        let afterSheet = composer.string
        main.makeFirstResponder(composer)
        let tookUndo = try SlackWindowKeysTests.press(undo, in: main, open: open)
        let afterUndo = composer.string
        let tookRedo = try SlackWindowKeysTests.press(redo, in: main, open: open)
        let afterRedo = composer.string
        await open.close()

        #expect(afterSheet == "typed", "\(SlackWindowKeysTests.takers)")
        #expect(tookUndo && afterUndo.isEmpty, "\(SlackWindowKeysTests.takers)")
        #expect(tookRedo && afterRedo == "typed", "\(SlackWindowKeysTests.takers)")
    }

    /// ⌘Z after ⌘B takes the bold off the selected words of the draft, and leaves the words.
    @Test func commandZUndoesAFormatInTheMessageBox() async throws {
        SlackWindowKeysTests.takers = []
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        let main = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        main.makeFirstResponder(composer)
        for character in "bold me" {
            main.sendEvent(try ComposerFocusRealWindowTests.key(String(character), main))
        }
        // An immediate burst waits for the saved draft. Select the actual text
        // once it arrives, without sleeping between keystrokes on the main actor.
        await open.scene.settle { composer.string == "bold me" }
        composer.setSelectedRange(NSRange(location: 0, length: 7))

        let tookBold = try SlackWindowKeysTests.press(MenuKeyEquivalent("b", [.command]), in: main, open: open)
        composer.setSelectedRange(NSRange(location: 0, length: 7))
        let bold = composer.formatsCoveringSelection().contains(.bold)
        let tookUndo = try SlackWindowKeysTests.press(MenuKeyEquivalent("z", [.command]), in: main, open: open)
        composer.setSelectedRange(NSRange(location: 0, length: 7))
        let stillBold = composer.formatsCoveringSelection().contains(.bold)
        let text = composer.string
        await open.close()

        #expect(tookBold && bold, "\(SlackWindowKeysTests.takers)")
        #expect(tookUndo && !stillBold && text == "bold me", "\(SlackWindowKeysTests.takers) \(text)")
    }
}
