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
    /// Asks the screen reader to speak `text` (`announcementRequested`) at `priority`.
    func announce(_ text: String, priority: VoiceOverPriority, from element: any NSAccessibilityElementProtocol)
    /// Tells the screen reader the layout changed and moves it to `element` (a view that covers the window opening on
    /// its first part).
    func moveScreenReader(to element: any NSAccessibilityElementProtocol)
}

extension AccessibilityPosting {
    /// Nothing, for a poster that has no screen reader to move.
    package func moveScreenReader(to element: any NSAccessibilityElementProtocol) {}
}

/// How urgently VoiceOver speaks an announcement: DESIGN.md 3.32.6's Priority column. A medium announcement waits for
/// what VoiceOver is saying; a high one interrupts it, which 3.32.6 keeps for health problems, notices and locks.
nonisolated package enum VoiceOverPriority: Sendable, Hashable, CaseIterable {
    /// Spoken when nothing else is (someone typing).
    case low
    /// Spoken after what VoiceOver is saying (new messages, a view, scope or filter change, search result counts, a
    /// toast, an error line).
    case medium
    /// Spoken at once (a tier-2 or tier-3 health problem, a server notice, a lock).
    case high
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
    /// for the application, its text carrying `priority` as its speech announcement priority.
    package func announce(_ text: String, priority: VoiceOverPriority, from element: any NSAccessibilityElementProtocol) {
        var spoken = AttributedString(text)
        spoken[AttributeScopes.AccessibilityAttributes.AnnouncementPriorityAttribute.self] =
            switch priority {
            case .low: .low
            case .medium: .default
            case .high: .high
            }
        AccessibilityNotification.Announcement(spoken).post()
    }

    /// The Accessibility framework's layout-changed notification naming `element`, which VoiceOver moves to.
    package func moveScreenReader(to element: any NSAccessibilityElementProtocol) {
        AccessibilityNotification.LayoutChanged(element).post()
    }
}

/// Whether a screen reader runs, read before an announcement (ES 1.8.9, DESIGN.md 3.32.6: announcements only while
/// VoiceOver runs): new messages, someone typing, a view, scope or filter change, search result counts.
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
