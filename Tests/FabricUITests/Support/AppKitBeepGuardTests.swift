import AppKit
import FabricTestScratchTesting
import Synchronization
import Testing

/// AppKit's own beeps in a test process (docs/TESTING.md section 2 "Devices"): the guard FabricTestBeeps installs as
/// the test bundle loads records the responder chain's beeps instead of playing them and silences AppKit's others; a
/// beep inside `AppKitBeeps.expecting` is collected, named, and one outside it fails the test that made it.
@MainActor
struct AppKitBeepGuardTests {
    /// The guard is in place in this process, before any test touched AppKit, and AppKit's other beeps are silent.
    @Test func guardIsInstalledAndAppKitsOtherBeepsAreSilent() {
        // Arrange
        let guarding = AppKitBeeps.isGuarding

        // Act
        let silent = AppKitBeeps.isSilent

        // Assert
        #expect(guarding)
        #expect(silent)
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

    /// A key-down event of `characters`.
    private static func key(_ characters: String) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 7))
    }
}
