import AppKit
import FabricComponents
import Testing

/// The Quick Look window steps through its series by ← and → (DESIGN.md 3.26.1, as Finder's Quick Look) although the
/// system preview inside it takes the arrow keys for itself (it scrolls a text file), and Escape and Space close it.
@MainActor
struct NativeMediaPreviewKeyTests {
    /// The window gives a plain key to its series before the view that holds the keyboard (C-127: the arrows reached
    /// Quick Look's own view, which kept them, so the series never stepped and the first file stayed).
    /// Mistake: the series asked only for keys no view took; a key with ⌘, ⌥ or ⌃ taken from the view.
    @Test func theSeriesHearsTheArrowsBeforeTheViewThatHoldsTheKeyboard() throws {
        // Arrange
        let swallower = KeySwallower(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let window = NativeMediaPreviewWindow(.quickLook, title: "first.txt", content: swallower)
        var heard: [UInt16] = []
        window.onKey = { event in
            heard.append(event.keyCode)
            return event.specialKey == .rightArrow || event.specialKey == .leftArrow
        }
        window.makeFirstResponder(swallower)
        let key = { (code: UInt16, special: Int, flags: NSEvent.ModifierFlags) in
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags.union([.function, .numericPad]), timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: String(UnicodeScalar(special)!), charactersIgnoringModifiers: String(UnicodeScalar(special)!),
                isARepeat: false, keyCode: code)
        }

        // Act
        window.sendEvent(try #require(key(124, NSRightArrowFunctionKey, [])))
        window.sendEvent(try #require(key(123, NSLeftArrowFunctionKey, [])))
        window.sendEvent(try #require(key(124, NSRightArrowFunctionKey, [.command])))
        let viewGot = swallower.keys
        window.close()

        // Assert
        #expect(heard == [124, 123], "\(heard)")
        #expect(viewGot == [124], "the view got \(viewGot)")
    }

    /// A view that keeps every key it is given, as Quick Look's preview keeps the arrows.
    final class KeySwallower: NSView {
        /// The key codes it kept.
        private(set) var keys: [UInt16] = []
        /// It holds the keyboard.
        override var acceptsFirstResponder: Bool { true }
        /// Keeps the key.
        override func keyDown(with event: NSEvent) {
            keys.append(event.keyCode)
        }
    }
}
