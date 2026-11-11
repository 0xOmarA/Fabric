internal import AppKit

/// FabricUI's unsafe island (BB 1.6): posting an accessibility notification for an element.
///
/// `NSAccessibility.post(element:notification:)` is a static method of the AppKit overlay's `NSAccessibility`
/// namespace, which the SDK marks unsafe under strict memory safety, and the C functions behind it are obsoleted in
/// Swift; the Accessibility framework's safe `AccessibilityNotification` has no focus-changed notification. Re-posting
/// `focusedUIElementChanged` for a row whose view an update replaced (ES 1.8.5, attack R1-P16) needs it, so this one
/// call is the island and every other caller goes through `AccessibilityPosting`. An announcement's priority (DESIGN.md
/// 3.32.6) travels in the notification's user info, which only the same call carries, so announcements go out here too.
enum AccessibilityNotificationIsland {
    /// Posts `notification` for `element`.
    static func post(_ notification: NSAccessibility.Notification, for element: any NSAccessibilityElementProtocol) {
        unsafe NSAccessibility.post(element: element, notification: notification)
    }

    /// Asks the screen reader to speak `text` at `priority`: `announcementRequested` for the application, with the
    /// announcement and its priority in the user info.
    static func announce(_ text: String, priority: NSAccessibilityPriorityLevel) {
        let info: [NSAccessibility.NotificationUserInfoKey: Any] = [.announcement: text, .priority: priority.rawValue]
        unsafe NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: info)
    }
}
