package import FabricRuntime
internal import FabricCore
package import Foundation
package import UserNotifications
internal import os

/// The `UNUserNotificationCenterDelegate` both roles install before `finishLaunching` (PN 1.8.7, F-PN16, F-PN17):
/// macOS hands a response to either process of the bundle, so both decode it the same way and give it to the shared
/// `NotificationResponseRouter`.
///
/// The response handler is the asynchronous form, so the OS completion handler runs only when the router returned,
/// which is after its command is committed to the account's inbox (PN 1.8.7: every command is in the inbox before
/// the completion handler runs). A notification shown while a Fabric process is frontmost is presented as a banner,
/// in the list and with its sound: suppression was already decided at commit, and during a handover the posting
/// process can be the headless one while the bundle is frontmost (PN 1.8.6).
///
/// ```swift
/// let delegate = NotificationResponseDelegate(router: router)
/// await presenter.install(delegate)          // the center keeps a weak reference; the role keeps the delegate
/// ```
package final class NotificationResponseDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    /// The role's router.
    private let router: NotificationResponseRouter

    /// A delegate handing responses to `router`.
    package init(router: NotificationResponseRouter) {
        self.router = router
    }

    /// Decodes the response and lets the router submit and activate; returns when the router has.
    package func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let fields = autoreleasepool { ResponseFields(response) }
        await respond(to: fields)
    }

    /// Hands a response read as `fields` to the router and returns what it did, once it did; nil for a response to a
    /// notification that is not Fabric's, which is ignored. The center's callback above calls it, and so does a test
    /// that stands where the center calls in (the capability tests, which cannot make a `UNNotificationResponse`).
    @discardableResult
    package func respond(to fields: ResponseFields) async -> ResponseOutcome? {
        guard case .fabric(let delivered) = ResponseMapping.read(fields) else {
            Log.notifications.notice("a response to a notification that is not Fabric's was ignored")
            return nil
        }
        return await respond(delivered)
    }

    /// Hands a decoded response to the role's router and returns what it did, once it has: what every response macOS
    /// delivers goes through, and what a test that composes the role as it ships clicks a delivered notification with.
    package func respond(_ delivered: DeliveredResponse) async -> ResponseOutcome {
        let outcome = await router.handle(delivered)
        Log.notifications.info("handled a notification response: \(String(describing: outcome), privacy: .public)")
        return outcome
    }

    /// Presents with banner, list and sound whichever Fabric process is frontmost.
    package func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions
    {
        NotificationResponseDelegate.foregroundPresentation
    }

    /// The options of a notification presented while a Fabric process is frontmost.
    package static let foregroundPresentation: UNNotificationPresentationOptions = [.banner, .list, .sound]
}
