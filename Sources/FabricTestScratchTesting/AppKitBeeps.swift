internal import FabricTestBeeps
internal import Foundation
internal import Synchronization
internal import Testing

/// AppKit's own beeps in a test process (docs/TESTING.md section 2 "Devices"; product owner 2026-11-09): silent, and a
/// test whose action makes AppKit beep fails, naming the beep, unless it expects it.
///
/// The guard itself is FabricTestBeeps, installed as the test bundle loads in every test process that has AppKit: the
/// responder chain's three ends where AppKit beeps (a key down, a command or text nobody handled) record the beep
/// instead of playing it, and AppKit's other beeps (`NSBeep()` in the text system, a control, a menu, a window) are
/// silent and heard through the line AppKit's sound log writes for each. Every beep the guard records reaches
/// `fabric_test_appkit_beep` below: inside `expecting(_:)` it is collected, anywhere else it is an issue of the test
/// whose action made it ("AppKit beeped: a keyDown: nobody handled at NSWindow, the end of the responder chain",
/// "AppKit beeped: NSBeep() from -[NSTextField textShouldEndEditing:]"). The guard never depends on the machine queue's
/// injected stopgap library. Fabric's own beeps go through its alert-sounds part (`InterfaceParts.sounds`), which tests
/// record instead.
///
/// ```swift
/// let (_, beeps) = AppKitBeeps.expecting { field.doCommand(by: #selector(NSResponder.insertTab(_:))) }
/// #expect(beeps.count == 1)
/// ```
package enum AppKitBeeps {
    /// The beeps of the innermost `expecting(_:)` scope of the current task, if any.
    @TaskLocal static var collecting: BeepCollection?

    /// Runs `body` with AppKit's beeps expected: each is collected instead of failing the test. Returns what `body`
    /// returned and the beeps, named, in order.
    package static func expecting<Value>(_ body: () throws -> Value) rethrows -> (value: Value, beeps: [String]) {
        let collection = BeepCollection()
        let value = try $collecting.withValue(collection, operation: body)
        return (value, collection.beeps)
    }

    /// Whether the guard replaced the responder chain's beeping ends in this process.
    package static var isGuarding: Bool {
        fabric_test_beeps_guarding()
    }

    /// Whether AppKit's other beeps are silent in this process.
    package static var isSilent: Bool {
        fabric_test_beeps_silent()
    }

    /// Whether the guard hears every `NSBeep()` of this process.
    package static var isListening: Bool {
        fabric_test_beeps_listening()
    }

    /// How many beeps the guard recorded in this process so far.
    package static var heard: Int {
        fabric_test_beeps_heard()
    }
}

/// The beeps one `expecting(_:)` scope collected.
final class BeepCollection: Sendable {
    /// The beeps, in order.
    private let collected = Mutex<[String]>([])

    /// The beeps so far.
    var beeps: [String] {
        collected.withLock { $0 }
    }

    /// Adds `beep`.
    func add(_ beep: String) {
        collected.withLock { $0.append(beep) }
    }
}

/// Where FabricTestBeeps hands each AppKit beep it recorded: collected inside `AppKitBeeps.expecting(_:)`, an issue of
/// the running test anywhere else (an issue of no test when no test is running, which still fails the run).
@_cdecl("fabric_test_appkit_beep")
func appKitBeeped(_ beep: NSString) {
    let named = beep as String
    if let collection = AppKitBeeps.collecting {
        collection.add(named)
        return
    }
    Issue.record(Comment(rawValue: named))
}
