internal import AppKit
internal import Foundation

/// The process's announcement that an assistive client reads it: the application's `AXEnhancedUserInterface`, as
/// VoiceOver sets it. SwiftUI builds the accessibility tree of its hosted content, and keeps it up to date as the content
/// changes, only while the flag is set. The flag is one for the whole process, so the announcement is counted: the first
/// `announce()` sets it and only the `withdraw()` that balances the last one clears it. Code that announces a reader around
/// its own reading (an accessibility test, beside other tests in its process) therefore never takes the tree away from
/// another reader still reading; when each set and cleared the flag itself, a test that ended cleared it under another, and
/// a state that other test's sheet moved to afterwards never reached its tree (the report sheet's Don't Send, 2026-11-22).
///
/// ```swift
/// AssistiveClient.announce()
/// defer { AssistiveClient.withdraw() }
/// ```
@MainActor
package enum AssistiveClient {
    /// The readers that announced and have not withdrawn.
    package private(set) static var readers = 0

    /// Announces one more reader: the first sets the application's flag. Whether the flag could be set (the application
    /// takes it from a client); `true` for a later reader, whose flag the first one set.
    @discardableResult
    package static func announce() -> Bool {
        readers += 1
        guard readers == 1 else {
            return true
        }
        return set(true)
    }

    /// Withdraws one reader's announcement: the last one clears the flag. A withdrawal with no reader left changes
    /// nothing.
    package static func withdraw() {
        guard readers > 0 else {
            return
        }
        readers -= 1
        if readers == 0 {
            set(false)
        }
    }

    /// Sets or clears the application's flag; whether the application took it.
    @discardableResult
    private static func set(_ announced: Bool) -> Bool {
        AccessibilityElement(NSApplication.shared)?.set("AXEnhancedUserInterface", to: NSNumber(value: announced)) ?? false
    }
}
