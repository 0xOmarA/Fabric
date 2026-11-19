internal import Accessibility
internal import AppKit

/// FabricUI's unsafe island (BB 1.6): posting accessibility notifications and reading the animated images setting.
///
/// `NSAccessibility.post(element:notification:)` is a static method of the AppKit overlay's `NSAccessibility`
/// namespace, which the SDK marks unsafe under strict memory safety, and the C functions behind it are obsoleted in
/// Swift; the Accessibility framework's safe `AccessibilityNotification` has no focus-changed notification. Re-posting
/// `focusedUIElementChanged` for a row whose view an update replaced (ES 1.8.5, attack R1-P16) needs it, so callers go through `AccessibilityPosting`.
/// The SDK also marks the `AccessibilitySettings` namespace unsafe.
///
/// Safety: the SDK marks the whole `NSAccessibility` namespace unsafe; this call passes only an element its caller
/// holds for the length of the call and a notification name, and keeps no pointer. The animated images accessors return
/// a Boolean and a notification name, with no borrowed storage.
enum AccessibilityNotificationIsland {
    /// Whether the system plays animated images automatically.
    static var animatedImagesEnabled: Bool {
        unsafe AccessibilitySettings.animatedImagesEnabled
    }

    /// Posted when the system changes the animated images setting.
    static var animatedImagesEnabledDidChangeNotification: Notification.Name {
        unsafe AccessibilitySettings.animatedImagesEnabledDidChangeNotification
    }

    /// Posts `notification` for `element`.
    static func post(_ notification: NSAccessibility.Notification, for element: any NSAccessibilityElementProtocol) {
        unsafe NSAccessibility.post(element: element, notification: notification)
    }
}
