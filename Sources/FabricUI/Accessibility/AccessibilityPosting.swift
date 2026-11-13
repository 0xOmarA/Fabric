package import AppKit
internal import SwiftUI

/// Where FabricUI posts accessibility notifications and announcements (ES 1.8.9).
///
/// Production posts through `NSAccessibility.post`; tests record the posts, because an assistive application is the
/// only other observer of a notification and a test must check that focus was re-posted to the same item after a
/// window shift (attack R1-P16) and that announcements stay within their rate limit (C102).
package protocol AccessibilityPosting: AnyObject {
    /// Posts `notification` for `element`.
    func post(_ notification: NSAccessibility.Notification, for element: any NSAccessibilityElementProtocol)
    /// Asks the screen reader to speak `text` (`announcementRequested` with high priority).
    func announce(_ text: String, from element: any NSAccessibilityElementProtocol)
    /// Asks the screen reader to speak `text` when it is done with what it says now, a polite live region's update
    /// (`announcementRequested` with low priority, which never interrupts).
    func announcePolitely(_ text: String, from element: any NSAccessibilityElementProtocol)
}

extension AccessibilityPosting {
    /// A poster that knows no priorities announces politely as it announces anything else.
    package func announcePolitely(_ text: String, from element: any NSAccessibilityElementProtocol) {
        announce(text, from: element)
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

    /// An announcement request through the Accessibility framework's safe API, which posts `announcementRequested`
    /// for the application.
    package func announce(_ text: String, from element: any NSAccessibilityElementProtocol) {
        AccessibilityNotification.Announcement(text).post()
    }

    /// The same request with the low speech priority, so VoiceOver finishes what it says first.
    package func announcePolitely(_ text: String, from element: any NSAccessibilityElementProtocol) {
        var words = AttributedString(text)
        words.accessibilitySpeechAnnouncementPriority = .low
        AccessibilityNotification.Announcement(words).post()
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
