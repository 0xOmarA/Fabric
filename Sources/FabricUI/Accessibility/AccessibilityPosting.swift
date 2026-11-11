package import AppKit

/// Where FabricUI posts accessibility notifications and announcements (ES 1.8.9).
///
/// Production posts through `NSAccessibility.post`; tests record the posts, because an assistive application is the
/// only other observer of a notification and a test must check that focus was re-posted to the same item after a
/// window shift (attack R1-P16) and that announcements stay within their rate limit (C102).
package protocol AccessibilityPosting: AnyObject {
    /// Posts `notification` for `element`.
    func post(_ notification: NSAccessibility.Notification, for element: any NSAccessibilityElementProtocol)
    /// Asks the screen reader to speak `text` at medium priority (`announcementRequested`).
    func announce(_ text: String, from element: any NSAccessibilityElementProtocol)
    /// Asks the screen reader to speak `text` at `priority` (`announcementRequested`, DESIGN.md 3.32.6's table).
    func announce(_ text: String, priority: AnnouncementPriority, from element: any NSAccessibilityElementProtocol)
}

extension AccessibilityPosting {
    /// A poster that keeps no priority speaks every announcement as `announce(_:from:)` does.
    package func announce(_ text: String, priority: AnnouncementPriority, from element: any NSAccessibilityElementProtocol) {
        announce(text, from: element)
    }
}

/// How urgently VoiceOver speaks an announcement (DESIGN.md 3.32.6): a high one interrupts what it is saying, a low
/// one waits and may be dropped.
nonisolated package enum AnnouncementPriority: Sendable, Hashable, CaseIterable {
    /// Someone typing.
    case low
    /// New messages, a view or filter change, a toast, an outcome.
    case medium
    /// A health problem, a server notice, a lock or a suspension.
    case high

    /// The system's level.
    var level: NSAccessibilityPriorityLevel {
        switch self {
        case .low: .low
        case .medium: .medium
        case .high: .high
        }
    }
}

/// Posts to the system's accessibility clients.
package final class SystemAccessibilityPoster: AccessibilityPosting {
    /// The poster.
    package init() {}

    /// `NSAccessibility.post(element:notification:)`, through FabricUI's one unsafe island (BB 1.6).
    package func post(_ notification: NSAccessibility.Notification, for element: any NSAccessibilityElementProtocol) {
        AccessibilityNotificationIsland.post(notification, for: element)
    }

    /// An announcement at medium priority.
    package func announce(_ text: String, from element: any NSAccessibilityElementProtocol) {
        announce(text, priority: .medium, from: element)
    }

    /// An announcement request for the application with its priority, through the island, since the Accessibility
    /// framework's safe `AccessibilityNotification.Announcement` carries no priority on a plain string.
    package func announce(_ text: String, priority: AnnouncementPriority, from element: any NSAccessibilityElementProtocol) {
        AccessibilityNotificationIsland.announce(text, priority: priority.level)
    }
}

/// Whether a screen reader runs, read when a message arrives (ES 1.8.9: announcements only while VoiceOver runs).
package protocol ScreenReaderStatus: AnyObject {
    /// Whether VoiceOver runs now.
    var state: ScreenReaderState { get }
}

/// Whether a screen reader runs.
nonisolated package enum ScreenReaderState: Sendable, Equatable {
    /// VoiceOver runs: new messages are announced.
    case running
    /// No screen reader runs: nothing is announced.
    case notRunning
}

/// The workspace's VoiceOver state.
package final class SystemScreenReaderStatus: ScreenReaderStatus {
    /// The status.
    package init() {}

    /// `NSWorkspace.shared.isVoiceOverEnabled`.
    package var state: ScreenReaderState {
        NSWorkspace.shared.isVoiceOverEnabled ? .running : .notRunning
    }
}
