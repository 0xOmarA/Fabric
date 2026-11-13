internal import FabricCore
internal import Foundation
package import UserNotifications

/// What Notification Center holds for the running bundle, read and emptied by a suite bundle's self-tests
/// (`--self-test delivered-notifications`, `--self-test remove-notifications`), so a check that drives the real app
/// reads the notifications macOS delivered, with their text, from a process of the bundle's own identifier (only such
/// a process may list them), and removes every one the check caused when it ends.
///
/// Unlike `UserNotificationPresenter.delivered()`, which keeps only what the reconciler needs, an entry keeps the text:
/// it exists only in suite bundles, on scratch accounts. Every Objective-C object is read inside the completion
/// handler's autorelease pool and never kept. An actor, as the presenter is, so the center is only used from its
/// executor.
///
/// ```swift
/// let contents = DeliveredContents()
/// let entries = await contents.read()
/// let left = await contents.removeAll()   // what the center still lists afterwards
/// ```
package actor DeliveredContents {
    /// The bundle's notification center.
    private let center: UNUserNotificationCenter

    /// The contents of `center`.
    package init(center: UNUserNotificationCenter) {
        self.center = center
    }

    /// The contents of the running bundle's notification center.
    package init() {
        center = UNUserNotificationCenter.current()
    }

    /// Every delivered notification of the bundle, whichever process added it, in the center's order.
    package func read() async -> [DeliveredContentEntry] {
        let center = center
        return await ExternalWait.wait(on: "notify.center.contents") { (resumer: TrackedResumer<[DeliveredContentEntry], Never>) in
            center.getDeliveredNotifications { notifications in
                resumer.resume(returning: autoreleasepool { notifications.map(DeliveredContentEntry.init) })
            }
        }
    }

    /// Removes every delivered notification of the bundle and every pending request, then answers what the center still
    /// lists: empty once the removal took. The center serves one connection's calls in order, so the read after the
    /// removal sees it.
    package func removeAll() async -> [DeliveredContentEntry] {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
        return await read()
    }
}

/// One delivered notification as Notification Center lists it.
package struct DeliveredContentEntry: Sendable, Equatable {
    /// The request identifier.
    package let identifier: String
    /// The category identifier.
    package let category: String
    /// The thread identifier (the conversation's group).
    package let thread: String
    /// The title.
    package let title: String
    /// The subtitle, empty when none.
    package let subtitle: String
    /// The body.
    package let body: String
    /// The activation URL in `userInfo`, empty when none.
    package let activation: String
    /// When the center delivered it, in seconds since 1970.
    package let delivered: Double

    /// An entry from its parts.
    package init(
        identifier: String, category: String, thread: String, title: String, subtitle: String, body: String, activation: String, delivered: Double
    ) {
        self.identifier = identifier
        self.category = category
        self.thread = thread
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.activation = activation
        self.delivered = delivered
    }

    /// The entry of `notification`.
    init(_ notification: UNNotification) {
        let request = notification.request
        let content = request.content
        self.init(
            identifier: request.identifier, category: content.categoryIdentifier, thread: content.threadIdentifier, title: content.title,
            subtitle: content.subtitle, body: content.body,
            activation: content.userInfo[NotificationContentMapping.activationKey] as? String ?? "",
            delivered: notification.date.timeIntervalSince1970)
    }
}
