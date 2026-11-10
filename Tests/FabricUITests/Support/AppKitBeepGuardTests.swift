import AppKit
import FabricTestScratchTesting
import Synchronization
import Testing

/// AppKit's own beeps in a test process (docs/TESTING.md section 2 "Devices"): the guard FabricTestBeeps installs as
/// the test bundle loads records the responder chain's beeps instead of playing them, silences AppKit's others and hears
/// each of those through AppKit's sound log; a beep inside `AppKitBeeps.expecting` is collected, named, and one outside
/// it fails the test that made it.
@MainActor
struct AppKitBeepGuardTests {
    /// The guard is in place in this process, before any test touched AppKit: AppKit's other beeps are silent and
    /// heard.
    @Test func guardIsInstalledAndAppKitsOtherBeepsAreSilentAndHeard() {
        // Arrange
        let guarding = AppKitBeeps.isGuarding

        // Act
        let silent = AppKitBeeps.isSilent
        let listening = AppKitBeeps.isListening

        // Assert
        #expect(guarding)
        #expect(silent)
        #expect(listening)
    }

    /// A beep AppKit makes itself past the responder chain, the text system's `NSBeep()` when a field's delegate refuses
    /// to end editing (as Tab or Return in a refusing field does), is heard through AppKit's sound log as it beeps,
    /// named by the method that beeped, and not played.
    @Test func textSystemBeepIsHeardNamedAndNotPlayed() {
        // Arrange
        let refusing = RefusingFieldDelegate()
        let field = NSTextField(string: "draft")
        field.delegate = refusing
        let before = AppKitBeeps.heard

        // Act
        let (ended, beeps) = AppKitBeeps.expecting {
            field.textShouldEndEditing(NSTextView())
        }

        // Assert
        #expect(!ended)
        #expect(beeps == [Self.textSystemBeep])
        #expect(AppKitBeeps.heard == before + 1)
        #expect(AppKitBeeps.isSilent)
    }

    /// A text-system beep the test does not expect fails it, naming the beep.
    @Test func unexpectedTextSystemBeepFailsTheTestNamingIt() {
        // Arrange
        let refusing = RefusingFieldDelegate()
        let field = NSTextField(string: "draft")
        field.delegate = refusing
        let named = Mutex<[String]>([])

        // Act
        withKnownIssue {
            _ = field.textShouldEndEditing(NSTextView())
        } matching: { issue in
            named.withLock { $0 += issue.comments.map(\.rawValue) }
            return true
        }

        // Assert
        #expect(named.withLock { $0 } == [Self.textSystemBeep])
    }

    /// A key down, a command and text that no responder handles reach the end of the chain, where AppKit would beep:
    /// each is recorded, named, and none is played.
    @Test func unhandledKeyCommandAndTextAreRecordedNotPlayed() throws {
        // Arrange
        let view = NSView()
        let key = try Self.key("x")
        let before = AppKitBeeps.heard

        // Act
        let (_, beeps) = AppKitBeeps.expecting {
            view.keyDown(with: key)
            view.doCommand(by: #selector(NSResponder.insertTab(_:)))
            view.insertText("x")
        }

        // Assert
        #expect(beeps == [
            "AppKit beeped: a keyDown: nobody handled at NSView, the end of the responder chain",
            "AppKit beeped: a insertTab: command nobody handled at NSView, the end of the responder chain",
            "AppKit beeped: text nobody inserted at NSView, the end of the responder chain",
        ])
        #expect(AppKitBeeps.heard == before + 3)
    }

    /// A command a responder of the chain handles never counts as a beep.
    @Test func handledCommandIsNoBeep() {
        // Arrange
        let field = NSTextView()

        // Act
        let (_, beeps) = AppKitBeeps.expecting {
            field.doCommand(by: #selector(NSResponder.selectAll(_:)))
        }

        // Assert
        #expect(beeps == [])
    }

    /// A beep the test does not expect fails it, naming the beep.
    @Test func unexpectedBeepFailsTheTestNamingIt() throws {
        // Arrange
        let view = NSView()
        let key = try Self.key("q")

        let named = Mutex<[String]>([])

        // Act
        withKnownIssue {
            view.keyDown(with: key)
        } matching: { issue in
            named.withLock { $0 += issue.comments.map(\.rawValue) }
            return true
        }

        // Assert
        #expect(named.withLock { $0 } == ["AppKit beeped: a keyDown: nobody handled at NSView, the end of the responder chain"])
    }

    /// A beep at a window something observes is named by the window's own class: key-value observing gives the window
    /// a runtime subclass (NSKVONotifying_NSWindow), and the beep still reads "at NSWindow".
    @Test func observedWindowsBeepIsNamedByItsOwnClass() throws {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 60), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let observation = window.observe(\.title) { _, _ in }
        defer { observation.invalidate() }
        let key = try Self.key("w")
        let runtimeClass = NSStringFromClass(try #require(object_getClass(window)))

        // Act
        let (_, beeps) = AppKitBeeps.expecting {
            window.keyDown(with: key)
        }

        // Assert
        #expect(runtimeClass.hasPrefix("NSKVONotifying_"))
        #expect(beeps == ["AppKit beeped: a keyDown: nobody handled at NSWindow, the end of the responder chain"])
    }

    /// The beep of `-[NSTextField textShouldEndEditing:]` refused by the field's delegate.
    private static let textSystemBeep = "AppKit beeped: NSBeep() from -[NSTextField textShouldEndEditing:]"

    /// A key-down event of `characters`.
    private static func key(_ characters: String) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 7))
    }
}

/// A field delegate that refuses to let editing end, as one does for a value it cannot take.
@MainActor
private final class RefusingFieldDelegate: NSObject, NSTextFieldDelegate {
    /// Refuses.
    func control(_ control: NSControl, textShouldEndEditing fieldEditor: NSText) -> Bool {
        false
    }
}
