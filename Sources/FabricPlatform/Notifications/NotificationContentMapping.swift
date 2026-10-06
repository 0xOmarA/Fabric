internal import FabricCore
package import FabricNotify
internal import Foundation
package import UserNotifications

/// How a `PresenterRequest` becomes UserNotifications content, and how a delivered notification and the
/// notification settings come back (PN 1.8.6, 1.8.1).
///
/// | `PresenterRequest` | `UNMutableNotificationContent` |
/// |---|---|
/// | `identifier` | the request identifier |
/// | `threadIdentifier` | `threadIdentifier` |
/// | `category` | `categoryIdentifier` |
/// | `content` | `title`, `subtitle`, `body` |
/// | `sound` | none, `.default` or `fabric-ring.caf` |
/// | `interruption` | `.active` or `.passive` (never `.timeSensitive`, which needs an entitlement this build does not embed) |
/// | `activation` | `userInfo["x-fabric-open"]` |
/// | `relevance` | `relevanceScore` |
/// | `marker` | `userInfo["x-fabric-health"]` for a health notice's tag |
///
/// Badges and attachments are never set: the Dock badge belongs to the UI role and no media leaves the store.
///
/// ```swift
/// let request = UNNotificationRequest(identifier: r.identifier.rawValue, content: NotificationContentMapping.content(of: r), trigger: nil)
/// ```
package enum NotificationContentMapping {
    /// The `userInfo` key of the activation URL.
    package static let activationKey = "x-fabric-open"
    /// The `userInfo` key of a health notice's tag.
    package static let healthTagKey = "x-fabric-health"
    /// The ring clip in the bundle's resources.
    package static let ringSound = "fabric-ring.caf"

    /// The content of `request`.
    package static func content(of request: PresenterRequest) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = request.content.title
        content.subtitle = request.content.subtitle ?? ""
        content.body = request.content.body
        content.threadIdentifier = request.threadIdentifier
        content.categoryIdentifier = request.category.rawValue
        content.sound = sound(request.sound)
        content.interruptionLevel = interruption(request.interruption)
        content.relevanceScore = request.relevance.score
        content.userInfo = userInfo(of: request)
        return content
    }

    /// The delivered entry of a notification with `identifier` and `userInfo`; a notification that is not Fabric's
    /// (its identifier is not of Fabric's format) is no entry.
    package static func delivered(identifier: String, userInfo: [AnyHashable: Any]) -> DeliveredReading {
        guard let parsed = try? NotificationIdentifier(identifier) else {
            return .foreign
        }
        guard parsed.isHealthNotice, let encoded = userInfo[healthTagKey] as? String, let tag = try? HealthNoticeTag(encoded: encoded) else {
            return .fabric(DeliveredNotification(identifier: parsed, marker: .plain))
        }
        return .fabric(DeliveredNotification(identifier: parsed, marker: .healthNotice(tag)))
    }

    /// The permission of settings with `status`, alert setting `alerts` and Notification Center setting `center`
    /// (PN 1.8.1): authorised (provisional and ephemeral included) with alerts or Notification Center enabled is
    /// `authorized`, authorised with both disabled `alertsOff`; a status a later macOS adds is `notDetermined`, under
    /// which nothing is presented and the app asks again.
    package static func authorization(status: UNAuthorizationStatus, alerts: UNNotificationSetting, center: UNNotificationSetting)
        -> PresenterAuthorization
    {
        switch status {
        case .authorized, .provisional, .ephemeral:
            return alerts == .enabled || center == .enabled ? .authorized : .alertsOff
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }

    /// The sound of `sound`.
    static func sound(_ sound: NotificationSound) -> UNNotificationSound? {
        switch sound {
        case .none: nil
        case .standard: .default
        case .ring: UNNotificationSound(named: UNNotificationSoundName(ringSound))
        }
    }

    /// The interruption level of `interruption`.
    static func interruption(_ interruption: Interruption) -> UNNotificationInterruptionLevel {
        switch interruption {
        case .active: .active
        case .passive: .passive
        }
    }

    /// The `userInfo` of `request`: the activation URL, and a health notice's tag.
    static func userInfo(of request: PresenterRequest) -> [AnyHashable: Any] {
        switch request.marker {
        case .plain:
            [activationKey: request.activation.text]
        case .healthNotice(let tag):
            [activationKey: request.activation.text, healthTagKey: tag.encoded]
        }
    }
}

/// A delivered notification as the presenter reads it.
package enum DeliveredReading: Sendable, Equatable {
    /// One of Fabric's.
    case fabric(DeliveredNotification)
    /// Not of Fabric's identifier format: never listed, so never removed.
    case foreign
}
