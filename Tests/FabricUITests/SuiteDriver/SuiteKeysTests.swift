import AppKit
@testable import FabricPlatform
import Foundation
import Testing

/// The in-app driver's `keys` command (`SuiteKeys`), which the real-app rows of the message box use to press keys in the
/// test copy's own window in process: the keys a token names; characters and editing keys reaching a text view's
/// `keyDown` and key bindings in a window of the test's own that is never shown; a key equivalent taken by the window's
/// views; one nothing takes, and a token it cannot read, refused with what was pressed before; the menu bar's matching of
/// an item's key. The menu bar's own items are not driven: the test host's menu bar is shared with other suites.
@MainActor
@Suite(.serialized)
struct SuiteKeysTests {
    /// A text view in a window of its own, never ordered on screen.
    static func textView() -> (NSWindow, NSTextView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 120), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        content.addSubview(view)
        window.contentView = content
        return (window, view)
    }

    /// A view that takes ⌘B as a key equivalent and counts it.
    final class TakesCommandB: NSView {
        var taken = 0
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "b" else {
                return super.performKeyEquivalent(with: event)
            }
            taken += 1
            return true
        }
    }

    @Test func tokensNameTheirKeys() throws {
        // Arrange
        let unreadable = ["text:", "enter", "hyper+x", "cmd+", "shift+ab", ""]

        // Act
        let typed = SuiteKeys.keys("text:ab")
        let newLine = SuiteKeys.keys("shift+return")
        let code = SuiteKeys.keys("opt+shift+cmd+c")
        let back = SuiteKeys.keys("shift+tab")
        let plus = SuiteKeys.keys("cmd++")
        let down = SuiteKeys.keys("down")

        // Assert
        #expect(typed?.map(\.characters) == ["a", "b"] && typed?.map(\.keyCode) == [0, 11])
        #expect(newLine == [SuiteKeys.Key(characters: "\r", keyCode: 36, modifiers: .shift)])
        #expect(code == [SuiteKeys.Key(characters: "c", keyCode: 8, modifiers: [.option, .shift, .command])])
        #expect(back?.first?.characters == "\u{19}" && back?.first?.modifiers == .shift)
        #expect(plus?.first?.characters == "+" && plus?.first?.modifiers == .command)
        #expect(down?.first?.keyCode == 125 && down?.first?.modifiers.contains(.function) == true)
        for token in unreadable {
            #expect(SuiteKeys.keys(token) == nil, "\(token) read as \(String(describing: SuiteKeys.keys(token)))")
        }
    }

    /// Characters, a space and the arrow and Backspace keys reach the text view as typed keys: "hello world", then Left
    /// and Backspace delete the "l" before the "d". The view takes the keyboard first.
    @Test func charactersAndEditingKeysReachTheTextView() {
        // Arrange
        let (window, view) = Self.textView()
        defer { window.close() }

        // Act
        let answer = SuiteKeys.press(["text:hello", "space", "text:world", "left", "backspace"], into: view, in: window)

        // Assert
        #expect(view.string == "hello word", "the view holds “\(view.string)”")
        #expect(answer.status == 0 && window.firstResponder === view)
        #expect(answer.out.split(separator: "\n").map(String.init) == [
            "text:hello: typed", "space: typed", "text:world: typed", "left: typed", "backspace: typed", "keyboard: NSTextView",
        ], "answered \(answer.out)")
    }

    /// ⌘B goes to the window's views as a key equivalent, which take it before any menu; the text is untouched.
    @Test func aKeyEquivalentGoesToTheWindowsViewsFirst() {
        // Arrange
        let (window, view) = Self.textView()
        defer { window.close() }
        let taker = TakesCommandB(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        window.contentView?.addSubview(taker)

        // Act
        let answer = SuiteKeys.press(["text:a", "cmd+b"], into: view, in: window)

        // Assert
        #expect(taker.taken == 1 && view.string == "a")
        #expect(answer.status == 0 && answer.out.contains("cmd+b: taken by the window's views"), "answered \(answer.out)")
    }

    /// A key equivalent nothing takes fails, naming it after the keys pressed before it, and the keys after it are not
    /// pressed; a token it cannot read fails before any key is pressed.
    @Test func aKeyNothingTakesAndAnUnreadableKeyFail() {
        // Arrange
        let (window, view) = Self.textView()
        defer { window.close() }

        // Act
        let untaken = SuiteKeys.press(["text:a", "ctrl+opt+shift+cmd+j", "text:b"], into: view, in: window)
        let afterUntaken = view.string
        let unreadable = SuiteKeys.press(["text:c", "hyper+x"], into: view, in: window)

        // Assert
        #expect(untaken.status == 4 && untaken.err.contains("text:a: typed") && untaken.err.contains("ctrl+opt+shift+cmd+j: no view"), "answered \(untaken.err)")
        #expect(afterUntaken == "a")
        #expect(unreadable.status == 64 && view.string == "a", "answered \(unreadable.err), the view holds “\(view.string)”")
    }

    /// A menu item's key matches the same character and modifiers; an upper-case key stands for Shift.
    @Test func aMenuItemsKeyMatchesItsCharacterAndModifiers() throws {
        // Arrange
        let numbered = NSMenuItem(title: "Numbered List", action: nil, keyEquivalent: "7")
        numbered.keyEquivalentModifierMask = [.command, .shift]
        let strike = NSMenuItem(title: "Strikethrough", action: nil, keyEquivalent: "X")
        strike.keyEquivalentModifierMask = [.command]
        let shiftSeven = try #require(SuiteKeys.keys("shift+cmd+7")?.first)
        let seven = try #require(SuiteKeys.keys("cmd+7")?.first)
        let shiftX = try #require(SuiteKeys.keys("shift+cmd+x")?.first)
        let commandX = try #require(SuiteKeys.keys("cmd+x")?.first)

        // Act
        let matched = [
            SuiteKeys.matches(numbered, shiftSeven), SuiteKeys.matches(numbered, seven), SuiteKeys.matches(strike, shiftX),
            SuiteKeys.matches(strike, commandX),
        ]

        // Assert
        #expect(matched == [true, false, true, false], "matched \(matched)")
    }

    /// The command reads its element and keys: without a key it answers its usage (64); an element nothing matches is
    /// answered as every in-app command answers one (3, or 2 with no windows).
    @Test func theCommandAsksForAnElementAndKeys() {
        // Arrange
        let pid = ProcessInfo.processInfo.processIdentifier
        let answer = { (argv: [String]) in SuiteDriverCommands.answer(argv, pid: pid) { NSApplication.shared }.answer }

        // Act
        let bare = answer(["keys", "\(pid)", "label=Message"])
        let nowhere = answer(["keys", "\(pid)", "label=no element is called this 7d1c", "text:a"])

        // Assert
        #expect(bare.status == 64)
        #expect([2, 3].contains(nowhere.status), "answered \(nowhere.status) \(nowhere.err)")
    }
}
