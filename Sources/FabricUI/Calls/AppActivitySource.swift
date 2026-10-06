internal import AppKit

/// Where the call surfaces learn whether the app is frontmost.
///
/// The ring mirror appears only while the app is active, so the coordinator reads the current activity and
/// subscribes to changes: a call that starts ringing while another application is in front is mirrored the
/// moment the user switches to Fabric, not before.
package protocol AppActivitySource: AnyObject {
    /// Whether the app is frontmost now.
    var current: AppActivity { get }
    /// Calls `onChange` on the main actor each time the activity changes, until the returned observation is
    /// released.
    func observe(_ onChange: @escaping @MainActor (AppActivity) -> Void) -> ActivityObservation
}

/// A subscription to activity changes; releasing it ends the subscription.
package final class ActivityObservation {
    /// The notification observers to remove.
    private var tokens: [any NSObjectProtocol]

    /// An observation owning `tokens`.
    init(tokens: [any NSObjectProtocol]) {
        self.tokens = tokens
    }

    /// An observation that owns nothing, for sources that never change.
    package init() {
        tokens = []
    }

    /// Removes the observers.
    isolated deinit {
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
        tokens = []
    }
}

/// The application's own activation state, from `NSApplication`'s notifications.
package final class ApplicationActivity: AppActivitySource {
    /// A source over the shared application.
    package init() {}

    /// `.active` while the shared application is frontmost.
    package var current: AppActivity {
        NSApplication.shared.isActive ? .active : .inactive
    }

    /// Observes activation and deactivation.
    package func observe(_ onChange: @escaping @MainActor (AppActivity) -> Void) -> ActivityObservation {
        let center = NotificationCenter.default
        let became = center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { onChange(.active) }
        }
        let resigned = center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { onChange(.inactive) }
        }
        return ActivityObservation(tokens: [became, resigned])
    }
}
