import AppKit

/// Follows the application's activation.
func follow(_ changed: @escaping @Sendable () -> Void) -> any NSObjectProtocol {
    NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
        changed()
    }
}

/// The same as an async sequence.
func changes() async {
    for await _ in NotificationCenter.default.notifications(named: NSApplication.didResignActiveNotification) {}
}
