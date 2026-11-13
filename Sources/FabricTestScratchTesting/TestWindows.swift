internal import FabricTestBeeps
internal import Foundation
internal import Synchronization
internal import Testing

/// The windows of a test process lie on the display the run asks for (FabricTestBeeps' `FabricTestWindows.h`): when
/// `FABRIC_WINDOW_SCREEN=builtin` and another display is attached, a window a test orders on screen or moves while it
/// shows, whose AppKit frame touches another display, and a menu a test pops up there, fail the test whose call did it,
/// naming the window's class, level and frame ("a window of the test process lies off the built-in display ...:
/// NSWindow, level 0, frame {{0, 0}, {800, 600}}, after makeKeyAndOrderFront:"). A window AppKit shows by itself, away
/// from any test's call, is an issue of no test, which still fails the run. A test about placement that puts a window on
/// another display on purpose runs that part inside `expectingOffScreen(_:)`, which collects the reports instead.
///
/// ```swift
/// let (_, windows) = TestWindows.expectingOffScreen { window.orderFront(nil) }
/// #expect(windows.count == 1)
/// ```
package enum TestWindows {
    /// The reports of the innermost `expectingOffScreen(_:)` scope of the current task, if any.
    @TaskLocal static var collecting: OffScreenCollection?

    /// Runs `body` with windows off the requested display expected: each report is collected instead of failing the
    /// test. Returns what `body` returned and the reports, in order.
    package static func expectingOffScreen<Value>(_ body: () throws -> Value) rethrows -> (value: Value, windows: [String]) {
        let collection = OffScreenCollection()
        let value = try $collecting.withValue(collection, operation: body)
        return (value, collection.windows)
    }

    /// Whether the guard replaced the window and menu calls in this process.
    package static var isWatching: Bool {
        fabric_test_windows_watching()
    }

    /// The windows and menus checked so far, and the time the checks took: the guard's cost.
    package static var checks: (count: Int, time: Duration) {
        (fabric_test_windows_checks(), .nanoseconds(fabric_test_windows_check_nanoseconds()))
    }

    /// How many windows and menus the guard reported so far.
    package static var reported: Int {
        fabric_test_windows_reported()
    }
}

/// The reports one `expectingOffScreen(_:)` scope collected.
final class OffScreenCollection: Sendable {
    /// The reports, in order.
    private let collected = Mutex<[String]>([])

    /// The reports so far.
    var windows: [String] {
        collected.withLock { $0 }
    }

    /// Adds `window`.
    func add(_ window: String) {
        collected.withLock { $0.append(window) }
    }
}

/// Where FabricTestBeeps hands each window or menu off the requested display: collected inside
/// `TestWindows.expectingOffScreen(_:)`, an issue of the running test anywhere else.
@_cdecl("fabric_test_window_off_screen")
func windowOffScreen(_ window: NSString) {
    let described = window as String
    if let collection = TestWindows.collecting {
        collection.add(described)
        return
    }
    Issue.record(Comment(rawValue: described))
}
