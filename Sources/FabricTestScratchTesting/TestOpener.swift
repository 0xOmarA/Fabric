internal import FabricTestBeeps
internal import Foundation
internal import Synchronization
internal import Testing

/// A test process opens nothing outside itself (FabricTestBeeps' `FabricTestOpener.h`; the lead, 2026-11-17: nothing a
/// test runs may open the default browser, or any app, on this Mac): a call that would open a link or a file in
/// another app, or show a file in Finder, opens nothing and fails the test whose call it was, naming the call ("openURL:
/// https://example.org/"). A window gives its links and files to a recorder instead (the app-role scene's
/// `StandInLinks`, a test copy's `RecordedLinkOpener`). A test of the guard itself runs the call inside
/// `expectingRefusal(_:)`, which collects the reports instead.
///
/// ```swift
/// let (_, refused) = TestOpener.expectingRefusal { NSWorkspace.shared.open(url) }
/// #expect(refused.count == 1)
/// ```
package enum TestOpener {
    /// The reports of the innermost `expectingRefusal(_:)` scope of the current task, if any.
    @TaskLocal static var collecting: RefusalCollection?

    /// Runs `body` with refused opens expected: each report is collected instead of failing the test. Returns what
    /// `body` returned and the reports, in order.
    package static func expectingRefusal<Value>(_ body: () throws -> Value) rethrows -> (value: Value, refused: [String]) {
        let collection = RefusalCollection()
        let value = try $collecting.withValue(collection, operation: body)
        return (value, collection.calls)
    }

    /// Whether the guard replaced NSWorkspace's open calls in this process.
    package static var isWatching: Bool {
        fabric_test_opener_watching()
    }

    /// How many opens the guard refused so far.
    package static var refused: Int {
        fabric_test_opener_refused()
    }
}

/// The reports one `expectingRefusal(_:)` scope collected.
final class RefusalCollection: Sendable {
    /// The reports, in order.
    private let collected = Mutex<[String]>([])

    /// The reports so far.
    var calls: [String] {
        collected.withLock { $0 }
    }

    /// Adds `call`.
    func add(_ call: String) {
        collected.withLock { $0.append(call) }
    }
}

/// Where FabricTestBeeps hands each open it refused: collected inside `TestOpener.expectingRefusal(_:)`, an issue of the
/// running test anywhere else.
@_cdecl("fabric_test_system_open")
func systemOpenRefused(_ call: NSString) {
    let described = "a test process asked the system to open something, and nothing opened: \(call as String); give the window a recorder (StandInLinks)"
    if let collection = TestOpener.collecting {
        collection.add(described)
        return
    }
    Issue.record(Comment(rawValue: described))
}
