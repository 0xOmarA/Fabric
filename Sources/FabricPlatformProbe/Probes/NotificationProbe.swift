internal import Foundation
internal import UserNotifications

/// The UserNotifications calls of the probes (PN-P5, PN-P6 and the automated checks PN-M1 to PN-M4, PN-M6 to
/// PN-M8).
///
/// Every call reports through a completion handler that writes a record, so no task is started (lint L8). Only
/// `requestAuthorization` can show a system prompt, and no check reaches it (product owner 2026-11-09): only the owner's
/// one-time setup command starts it, as the one-shot probe `OneShotProbe.requestNotifications` (step 4 of
/// Tests/Platform/ManualChecks.md, next to the driver's Screen Recording request). The checks read the permission and
/// report it as not granted when it is not.
enum NotificationProbe {
    /// The category of every probe notification: a text reply and one action button, so PN-M1 can see which
    /// process receives each kind of response.
    static let categoryIdentifier = "probe"

    /// Registers the probe category; both roles do it, as both install Fabric's response router (PN 1.8.7).
    static func registerCategories() {
        let reply = UNTextInputNotificationAction(
            identifier: "reply", title: "Reply", options: [], textInputButtonTitle: "Send", textInputPlaceholder: "Reply")
        let markRead = UNNotificationAction(identifier: "markRead", title: "Mark as Read", options: [])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(
                identifier: categoryIdentifier, actions: [reply, markRead], intentIdentifiers: [], options: [])
        ])
    }

    /// Posts a notification with `identifier`, naming the posting role, its pid and the identifier in its body;
    /// the identifier is what `FabricTestDriver` finds the banner by. It carries no sound: the suite reads banners, and a
    /// test makes no sound.
    static func post(identifier: String, role: ProbeRole, then report: @escaping @Sendable ([String: String]) -> Void) {
        let content = UNMutableNotificationContent()
        content.title = "Fabric platform probe"
        content.body =
            "Posted by the \(role.rawValue) role (pid \(ProcessInfo.processInfo.processIdentifier)) as \(identifier)."
        content.categoryIdentifier = categoryIdentifier
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            report(outcome(of: error).merging(["identifier": identifier]) { current, _ in current })
        }
    }

    /// Reports the identifiers of every delivered notification of this bundle, comma separated and sorted.
    static func listDelivered(then report: @escaping @Sendable ([String: String]) -> Void) {
        UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
            let identifiers = notifications.map(\.request.identifier).sorted()
            report(["delivered": identifiers.joined(separator: ","), "count": String(identifiers.count)])
        }
    }

    /// Removes one delivered notification; the suite lists again to see whether it went.
    static func remove(identifier: String) -> [String: String] {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
        return ["removed": identifier]
    }

    /// Removes every delivered notification of this bundle.
    static func removeAllDelivered() -> [String: String] {
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        return ["removed": "all"]
    }

    /// Reports the authorization status by name.
    static func authorization(then report: @escaping @Sendable ([String: String]) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            report(["authorization": authorizationName(settings.authorizationStatus)])
        }
    }

    /// Requests alert, sound and badge authorization and reports whether it was granted or the error.
    static func requestAuthorization(then report: @escaping @Sendable ([String: String]) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            let decision = granted ? AuthorizationDecision.granted : AuthorizationDecision.notGranted
            report(outcome(of: error).merging(["decision": decision.rawValue]) { current, _ in current })
        }
    }

    /// Stable names of `UNAuthorizationStatus`; a case added by a later macOS is named with its raw value.
    static func authorizationName(_ status: UNAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: "notDetermined"
        case .denied: "denied"
        case .authorized: "authorized"
        case .provisional: "provisional"
        case .ephemeral: "ephemeral"
        @unknown default: "unknown(\(status.rawValue))"
        }
    }

    /// The record values of a completion error: `posted`, or `failed` with the error's domain and code.
    private static func outcome(of error: (any Error)?) -> [String: String] {
        guard let error else {
            return ["outcome": "posted"]
        }
        let described = error as NSError
        return ["outcome": "failed", "domain": described.domain, "code": String(described.code)]
    }
}

/// Whether a request for notification authorization was granted.
enum AuthorizationDecision: String {
    /// The user allowed notifications (or had already).
    case granted
    /// The request was declined, failed or could not prompt.
    case notGranted
}
