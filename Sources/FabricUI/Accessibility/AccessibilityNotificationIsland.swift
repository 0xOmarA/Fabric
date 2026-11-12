internal import AppKit

/// FabricUI's unsafe island (BB 1.6): posting an accessibility notification for an element.
///
/// `NSAccessibility.post(element:notification:)` is a static method of the AppKit overlay's `NSAccessibility`
/// namespace, which the SDK marks unsafe under strict memory safety, and the C functions behind it are obsoleted in
/// Swift; the Accessibility framework's safe `AccessibilityNotification` has no focus-changed notification. Re-posting
/// `focusedUIElementChanged` for a row whose view an update replaced (ES 1.8.5, attack R1-P16) needs it, so this one
/// call is the island and every other caller goes through `AccessibilityPosting`.
///
/// Safety: the SDK marks the whole `NSAccessibility` namespace unsafe; this call passes only an element its caller
/// holds for the length of the call and a notification name, and keeps no pointer.
enum AccessibilityNotificationIsland {
    /// Posts `notification` for `element`.
    static func post(_ notification: NSAccessibility.Notification, for element: any NSAccessibilityElementProtocol) {
        unsafe NSAccessibility.post(element: element, notification: notification)
    }
}
