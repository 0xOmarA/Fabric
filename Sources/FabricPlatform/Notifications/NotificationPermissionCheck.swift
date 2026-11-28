internal import FabricCore
package import FabricNotify
internal import Foundation
package import UserNotifications

/// The notification permission of the running bundle as macOS reports it, read and (only when told to) asked for by a
/// suite bundle's self-tests (`--self-test notification-permission`, `--self-test request-notification-permission`):
/// the acceptance runner starts every notification row by reading it on the notification test identity and skips the
/// row in one line when it may not post, and the owner grants it once through the request, the one self-test that shows
/// the system's prompt.
///
/// The presenter's own reading (`NotificationPermission`) reduces the settings to what posting needs; this keeps the
/// status, whether alerts are on and the alert style, which a check of the real app needs to tell why it cannot post.
///
/// ```swift
/// let check = NotificationPermissionCheck()
/// let reading = await check.read()          // status, alerts, alertStyle
/// let asked = await check.request()         // shows the system prompt while the status is notDetermined
/// ```
package actor NotificationPermissionCheck: NotificationPermissionChecking {
    /// The bundle's notification center.
    private let center: UNUserNotificationCenter

    /// The check of the running bundle's notification center.
    package init() {
        center = UNUserNotificationCenter.current()
    }

    /// The permission as it stands; reading it never asks for it.
    package func read() async -> NotificationPermissionReading {
        let center = center
        return await ExternalWait.wait(on: "notify.center.permissionCheck") { (resumer: TrackedResumer<NotificationPermissionReading, Never>) in
            center.getNotificationSettings { settings in
                resumer.resume(
                    returning: autoreleasepool {
                        NotificationPermissionReading(
                            status: Self.name(of: settings.authorizationStatus), alerts: Self.name(of: settings.alertSetting),
                            alertStyle: Self.name(of: settings.alertStyle), badge: Self.name(of: settings.badgeSetting))
                    })
            }
        }
    }

    /// Asks for alerts and the badge, as a suite bundle's presenter would (`NotificationSounds.silent`): macOS shows its prompt
    /// while the status is `notDetermined` and answers at once otherwise. Returns whether it was granted.
    package func request() async -> AuthorizationRequestOutcome {
        let permission = CenterPermission(center)
        return await ExternalWait.wait(on: "notify.center.permissionRequest") { (resumer: TrackedResumer<AuthorizationRequestOutcome, Never>) in
            permission.ask(for: NotificationSounds.silent.authorizationOptions) { outcome in
                resumer.resume(returning: outcome)
            }
        }
    }

    /// The report name of an authorization status.
    package static func name(of status: UNAuthorizationStatus) -> String {
        switch status {
        case .authorized: "authorized"
        case .denied: "denied"
        case .notDetermined: "notDetermined"
        case .provisional: "provisional"
        case .ephemeral: "ephemeral"
        @unknown default: "unknown"
        }
    }

    /// The report name of a notification setting.
    package static func name(of setting: UNNotificationSetting) -> String {
        switch setting {
        case .enabled: "enabled"
        case .disabled: "disabled"
        case .notSupported: "notSupported"
        @unknown default: "unknown"
        }
    }

    /// The report name of an alert style.
    package static func name(of style: UNAlertStyle) -> String {
        switch style {
        case .none: "none"
        case .banner: "banner"
        case .alert: "alert"
        @unknown default: "unknown"
        }
    }
}

/// Where the permission self-tests read the permission and ask for it: the bundle's center
/// (`NotificationPermissionCheck`), a recorder in tests.
package protocol NotificationPermissionChecking: Sendable {
    /// The permission as it stands, asking nothing.
    func read() async -> NotificationPermissionReading
    /// Asks for the permission, which shows the system's prompt while it is undecided.
    func request() async -> AuthorizationRequestOutcome
}

/// The notification permission as `NotificationPermissionCheck` reads it, in report names.
package struct NotificationPermissionReading: Sendable, Equatable {
    /// `authorized`, `denied`, `notDetermined`, `provisional` or `ephemeral`.
    package let status: String
    /// Whether alerts are on: `enabled`, `disabled` or `notSupported`.
    package let alerts: String
    /// `none`, `banner` or `alert`.
    package let alertStyle: String
    /// Whether the Dock badge is on: `enabled`, `disabled`, or `notSupported` while it was never asked for.
    package let badge: String

    /// A reading of its parts.
    package init(status: String, alerts: String, alertStyle: String, badge: String = "notSupported") {
        self.status = status
        self.alerts = alerts
        self.alertStyle = alertStyle
        self.badge = badge
    }
}
