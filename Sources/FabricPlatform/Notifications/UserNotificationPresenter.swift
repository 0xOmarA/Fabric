package import FabricCore
package import FabricNotify
package import Foundation
package import UserNotifications
internal import os

/// The bundle's `NotificationPresenter` over `UNUserNotificationCenter` (PN 1.8.6), off the main thread (PN Law 12).
///
/// Both roles have one bundle identifier, so this presenter lists, adds and removes the same notifications and reads
/// the same permission in both (F-PN12, F-PN21); there is no bundle tag in any identifier and no poster state here.
/// The reconciler calls it sequentially within a pass and reads the delivered list before its store snapshot
/// (PN 1.8.3). Both roles register the same categories at start (`registerCategories`) and install the same
/// response delegate (`install`).
///
/// Every answer of the center is an `ExternalWait` over its completion handler (backbone 3.7, CR-W13-19): the waiting
/// task waits on the system, not on a tracked task, and the answer is reduced to Fabric's values on the thread the center
/// calls back on. The Objective-C objects of each call (the request built for an add, the delivered notifications read
/// back) are made and read by the callback adapter (`notificationRequest(for:)`, `fabricEntries(of:)`) inside its own
/// autorelease pool and never kept, so none outlives its call however long the agent runs (PN-S28b's presenter clause,
/// counted by FabricPlatformTests' weak-reference census).
///
/// The permission is read from `notificationSettings()` at each call, never cached; posting is decided from it, not
/// from an `add` failure, because macOS completes an add under `denied` without an error (F-PN32). An add the center
/// refuses as invalid is `refused` (the row is rejected and the lane continues); any other failure is `unavailable`
/// (retried under the backbone's policy).
///
/// UserNotifications needs the process to run from an application bundle; outside one (`swift run`, tests, the test
/// host) `UNUserNotificationCenter.current()` raises an Objective-C exception, so creating the presenter there throws
/// instead, and those processes use `RecordingPresenter`. In a bundle assembled for a test suite the presenter posts
/// every notification without sound and never asks for the permission (`NotificationSounds.silent`, read from the
/// bundle), so a suite's agent or app never plays a notification sound or the ring through the Mac's speakers and never
/// raises the permission prompt.
///
/// ```swift
/// let presenter = try UserNotificationPresenter()
/// await presenter.registerCategories(vocabulary: vocabulary)
/// await presenter.install(delegate)
/// ```
package actor UserNotificationPresenter: NotificationPresenter {
    /// The bundle's notification center.
    private let center: UNUserNotificationCenter
    /// Whether the bundle's notifications carry sound: not in a suite bundle.
    package let sounds: NotificationSounds

    /// The presenter of the running application bundle (or of `bundle`, which must be the running one), its sounds
    /// read from that bundle.
    package init(bundle: Bundle = .main) throws(PresenterSetupError) {
        guard bundle.bundleURL.pathExtension == "app", bundle.bundleIdentifier != nil else {
            throw .notInAnApplicationBundle
        }
        center = UNUserNotificationCenter.current()
        sounds = NotificationSounds(of: bundle)
    }

    /// Registers Fabric's categories, titled with `vocabulary`.
    package func registerCategories(vocabulary: CategoryVocabulary) {
        center.setNotificationCategories(NotificationCategoryTable.categories(vocabulary: vocabulary))
    }

    /// Installs the response delegate; the center holds it weakly, so the role keeps it alive.
    package func install(_ delegate: NotificationResponseDelegate) {
        center.delegate = delegate
    }

    /// The bundle's notification permission, read now.
    package func authorization() async -> PresenterAuthorization {
        let center = center
        return await ExternalWait.wait(on: "notify.center.settings") { (resumer: TrackedResumer<PresenterAuthorization, Never>) in
            center.getNotificationSettings { settings in
                resumer.resume(
                    returning: autoreleasepool {
                        NotificationContentMapping.authorization(
                            status: settings.authorizationStatus, alerts: settings.alertSetting,
                            center: settings.notificationCenterSetting)
                    })
            }
        }
    }

    /// Asks for alerts and sounds; shows the system prompt while the permission is `notDetermined` (F-PN20). A bundle
    /// assembled for a test suite never asks (no test raises a permission prompt, docs/TESTING.md section 2 "Devices"):
    /// it answers from the permission as it stands, granted only while authorised, which the owner's one-time setup
    /// gives.
    package func requestAuthorization() async -> AuthorizationRequestOutcome {
        guard sounds.asksForPermission else {
            Log.notifications.notice("a suite bundle never asks for the notification permission; it reads it")
            return Self.standingAnswer(await authorization())
        }
        let center = center
        let options = sounds.authorizationOptions
        return await ExternalWait.wait(on: "notify.center.request") { (resumer: TrackedResumer<AuthorizationRequestOutcome, Never>) in
            center.requestAuthorization(options: options) { granted, error in
                guard let error else {
                    resumer.resume(returning: granted ? .granted : .notGranted)
                    return
                }
                Log.notifications.error("the notification permission request failed: code \((error as NSError).code, privacy: .public)")
                resumer.resume(returning: .failed)
            }
        }
    }

    /// The answer a suite bundle gives instead of asking: granted while the permission is authorised, not granted
    /// otherwise.
    package static func standingAnswer(_ authorization: PresenterAuthorization) -> AuthorizationRequestOutcome {
        switch authorization {
        case .authorized, .alertsOff: .granted
        case .denied, .notDetermined: .notGranted
        }
    }

    /// Every delivered notification of the bundle with Fabric's identifier format, whichever process added it.
    package func delivered() async throws(PresenterFailure) -> [DeliveredNotification] {
        let center = center
        return await ExternalWait.wait(on: "notify.center.delivered") { (resumer: TrackedResumer<[DeliveredNotification], Never>) in
            center.getDeliveredNotifications { notifications in
                resumer.resume(returning: autoreleasepool { Self.fabricEntries(of: notifications.map(\.request)) })
            }
        }
    }

    /// The delivered notifications with Fabric's identifier format among the requests of the center's delivered
    /// notifications, read inside an autorelease pool and reduced to Fabric's values, so nothing read here outlives it.
    package static func fabricEntries(of requests: [UNNotificationRequest]) -> [DeliveredNotification] {
        autoreleasepool {
            requests.compactMap { request in
                switch NotificationContentMapping.delivered(identifier: request.identifier, userInfo: request.content.userInfo) {
                case .fabric(let entry): return entry
                case .foreign: return nil
                }
            }
        }
    }

    /// The center's request for `request` in a bundle whose notifications carry sound as `sounds` says, built inside an
    /// autorelease pool, so nothing the content mapping autoreleases outlives the call; the center holds the request only
    /// until its add completes.
    package static func notificationRequest(for request: PresenterRequest, sounds: NotificationSounds) -> UNNotificationRequest {
        autoreleasepool {
            UNNotificationRequest(
                identifier: request.identifier.rawValue, content: NotificationContentMapping.content(of: request, sounds: sounds), trigger: nil)
        }
    }

    /// Adds `request`, replacing a delivered notification with the same identifier.
    package func add(_ request: PresenterRequest) async throws(PresenterFailure) {
        let notification = Self.notificationRequest(for: request, sounds: sounds)
        let center = center
        try await ExternalWait.wait(on: "notify.center.add") { (resumer: TrackedResumer<Void, PresenterFailure>) in
            center.add(notification) { error in
                guard let error else {
                    resumer.resume(returning: ())
                    return
                }
                let failure = PresenterErrorMapping.failure(domain: (error as NSError).domain, code: (error as NSError).code)
                Log.notifications.error(
                    "adding a notification failed: \(String(describing: failure), privacy: .public), code \((error as NSError).code, privacy: .public)")
                resumer.resume(throwing: failure)
            }
        }
    }

    /// Removes delivered notifications by identifier.
    package func remove(_ identifiers: [NotificationIdentifier]) async {
        guard !identifiers.isEmpty else {
            return
        }
        center.removeDeliveredNotifications(withIdentifiers: identifiers.map(\.rawValue))
    }
}

/// How an `add` error becomes a `PresenterFailure`.
package enum PresenterErrorMapping {
    /// The failure of an error of `domain` with `code`: `refused(.invalidRequest)` for the `UNError` codes that name a request the center will never accept (invalid
    /// attachments, content or trigger), `unavailable(.centerError)` for every other error, which may pass.
    package static func failure(domain: String, code: Int) -> PresenterFailure {
        guard domain == UNErrorDomain, let code = UNError.Code(rawValue: code) else {
            return .unavailable(.centerError)
        }
        switch code {
        case .attachmentInvalidURL, .attachmentUnrecognizedType, .attachmentInvalidFileSize, .attachmentNotInDataStore,
            .attachmentMoveIntoDataStoreFailed, .attachmentCorrupt, .notificationInvalidNoDate, .notificationInvalidNoContent,
            .contentProvidingObjectNotAllowed, .contentProvidingInvalid, .badgeInputInvalid:
            return .refused(.invalidRequest)
        case .notificationsNotAllowed:
            return .unavailable(.centerError)
        @unknown default:
            return .unavailable(.centerError)
        }
    }
}

/// Why the presenter cannot be created.
package enum PresenterSetupError: Error, Sendable, Equatable {
    /// The process does not run from an application bundle, so UserNotifications is unavailable.
    case notInAnApplicationBundle
}
