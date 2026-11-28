internal import FabricCore
package import FabricNotify
package import Foundation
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
/// | `sound` | none, `.default` or `fabric-ring.caf`; none for every request of a suite bundle (`NotificationSounds.silent`) |
/// | `interruption` | `.active` or `.passive` (never `.timeSensitive`, which needs an entitlement this build does not embed) |
/// | `activation` | `userInfo["x-fabric-open"]` |
/// | `relevance` | `relevanceScore` |
/// | `marker` | `userInfo["x-fabric-health"]` for a health notice's tag |
///
/// Badges and attachments are never set: the Dock badge belongs to the UI role and no media leaves the store.
///
/// ```swift
/// let content = NotificationContentMapping.content(of: r, sounds: NotificationSounds(of: .main))
/// let request = UNNotificationRequest(identifier: r.identifier.rawValue, content: content, trigger: nil)
/// ```
package enum NotificationContentMapping {
    /// The `userInfo` key of the activation URL.
    package static let activationKey = "x-fabric-open"
    /// The `userInfo` key of a health notice's tag.
    package static let healthTagKey = "x-fabric-health"
    /// The ring clip in the bundle's resources.
    package static let ringSound = "fabric-ring.caf"

    /// The content of `request` in a bundle whose notifications carry sound as `sounds` says.
    package static func content(of request: PresenterRequest, sounds: NotificationSounds) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = request.content.title
        content.subtitle = request.content.subtitle ?? ""
        content.body = request.content.body
        content.threadIdentifier = request.threadIdentifier
        content.categoryIdentifier = request.category.rawValue
        content.sound = sound(request.sound, sounds: sounds)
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

    /// The sound of `sound`, none at all when the bundle's notifications are `silent`.
    static func sound(_ sound: NotificationSound, sounds: NotificationSounds) -> UNNotificationSound? {
        switch (sounds, sound) {
        case (.silent, _), (.played, .none): nil
        case (.played, .standard): .default
        case (.played, .ring): UNNotificationSound(named: UNNotificationSoundName(ringSound))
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

/// Whether a bundle's notifications carry sound (ES 1.6.6, E5; PN 1.8.6): the shipping app's play their sound, the
/// default sound or the ring, and a bundle `scripts/bundle.sh` assembled for a test suite (its `Info.plist` carries
/// `FabricTestSuite`) posts every notification without one and asks for no sound permission, because a test runs it and
/// a test never makes a sound. Both roles' presenters read it from their bundle (`UserNotificationPresenter`), so neither
/// can be handed the shipping app's sounds in a suite bundle.
///
/// ```swift
/// let content = NotificationContentMapping.content(of: request, sounds: NotificationSounds(of: .main))
/// ```
nonisolated package enum NotificationSounds: Sendable, Equatable {
    /// The shipping app: each notification plays its sound.
    case played
    /// A suite bundle, or anything that is no application bundle: no notification makes a sound.
    case silent

    /// The `Info.plist` key of a bundle assembled for a test suite, the one the roles' launch options read.
    package static let suiteKey = "FabricTestSuite"

    /// The sounds of a process whose main bundle is `bundle`: played only in an application bundle without the suite key.
    package init(of bundle: Bundle) {
        guard bundle.bundleURL.pathExtension == "app", bundle.bundleIdentifier != nil, bundle.object(forInfoDictionaryKey: Self.suiteKey) == nil
        else {
            self = .silent
            return
        }
        self = .played
    }

    /// What the presenter asks the user to allow: alerts, sounds and the Dock badge in the shipping app, alerts and the
    /// badge in a suite bundle. Without the badge among them, macOS hides the app's Dock badge once notifications are
    /// allowed (E11, 2026-11-28: the unread count never showed on the notification test identity).
    package var authorizationOptions: UNAuthorizationOptions {
        switch self {
        case .played: [.alert, .sound, .badge]
        case .silent: [.alert, .badge]
        }
    }

    /// Whether the presenter may ask for the permission, which shows the system prompt: only the shipping app; a suite
    /// bundle reads the permission as it stands (no test raises a permission prompt, docs/TESTING.md 2 "Devices").
    package var asksForPermission: Bool {
        switch self {
        case .played: true
        case .silent: false
        }
    }
}
