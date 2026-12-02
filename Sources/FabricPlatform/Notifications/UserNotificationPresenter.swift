package import FabricCore
package import FabricNotify
package import Foundation
package import UserNotifications
internal import Synchronization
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
/// An add completes before the center lists the notification, so the delivered list also reports this process's
/// adds the center has not listed yet, for at most `UnlistedAdds.grace` (`UnlistedAdds`): otherwise a pass in between
/// reads the notification it just added as dismissed by the user and removes it on the next pass.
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
/// raises the permission prompt. The permission is read and asked for only through `NotificationPermission`, which
/// holds that rule.
///
/// ```swift
/// let presenter = try UserNotificationPresenter(time: time)
/// await presenter.registerCategories(vocabulary: vocabulary)
/// await presenter.install(delegate)
/// ```
package actor UserNotificationPresenter: NotificationPresenter {
    /// The bundle's notification center.
    private let center: UNUserNotificationCenter
    /// Whether the bundle's notifications carry sound: not in a suite bundle.
    package let sounds: NotificationSounds
    /// The bundle's permission, read and asked for over the center.
    private let permission: NotificationPermission
    /// The clock the adds the center has not listed yet are timed on: the continuous clock of the role's time.
    private let clock: OpenedClock
    /// This process's adds the center has not listed yet.
    private var unlisted = UnlistedAdds()

    /// The presenter of the running application bundle (or of `bundle`, which must be the running one), its sounds
    /// read from that bundle, timing the adds the center has not listed yet on `time`.
    package init(bundle: Bundle = .main, time: TimeSource) throws(PresenterSetupError) {
        guard bundle.bundleURL.pathExtension == "app", bundle.bundleIdentifier != nil else {
            throw .notInAnApplicationBundle
        }
        center = UNUserNotificationCenter.current()
        sounds = NotificationSounds(of: bundle)
        let permissionCenter: any NotificationPermissionCenter
        if case .suite = SuiteMark(bundle: bundle),
           let fixture = SuitePermissionCenter(ProcessInfo.processInfo.environment["FABRIC_SUITE_NOTICE_PERMISSION"]) {
            permissionCenter = fixture
        } else {
            permissionCenter = CenterPermission(center)
        }
        permission = NotificationPermission(of: bundle, center: permissionCenter)
        clock = OpenedClock.continuous(of: time)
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
        await permission.read()
    }

    /// Asks for the permission in the shipping app, answering from it as it stands in a suite bundle
    /// (`NotificationPermission.request()`).
    package func requestAuthorization() async -> AuthorizationRequestOutcome {
        await permission.request()
    }

    /// Every delivered notification of the bundle with Fabric's identifier format, whichever process added it, and this
    /// process's adds the center has not listed yet (`UnlistedAdds`).
    package func delivered() async throws(PresenterFailure) -> [DeliveredNotification] {
        let center = center
        let listed = await ExternalWait.wait(on: "notify.center.delivered") { (resumer: TrackedResumer<[DeliveredNotification], Never>) in
            center.getDeliveredNotifications { notifications in
                resumer.resume(returning: autoreleasepool { Self.fabricEntries(of: notifications.map(\.request)) })
            }
        }
        return unlisted.merged(with: listed, at: clock.now)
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
                identifier: request.identifier.rawValue, content: NotificationContentMapping.content(of: request, sounds: sounds),
                trigger: trigger(of: request.timing))
        }
    }

    /// The center's trigger of `timing`: none (at once), or a one-time interval.
    package static func trigger(of timing: PresentationTiming) -> UNTimeIntervalNotificationTrigger? {
        switch timing {
        case .now:
            return nil
        case .after(let delay):
            let (seconds, attoseconds) = delay.components
            return UNTimeIntervalNotificationTrigger(timeInterval: max(1, Double(seconds) + Double(attoseconds) / 1e18), repeats: false)
        }
    }

    /// Adds `request`, replacing a delivered notification with the same identifier, and reports it as delivered until
    /// the center lists it; a request shown after a delay is not delivered yet, so it is not reported.
    package func add(_ request: PresenterRequest) async throws(PresenterFailure) {
        await awaitListing(of: request.identifier)
        try await addToCenter(request)
        guard case .now = request.timing else {
            return
        }
        unlisted.added(DeliveredNotification(identifier: request.identifier, marker: request.marker), at: clock.now)
    }

    /// Gives `request` to the center.
    private func addToCenter(_ request: PresenterRequest) async throws(PresenterFailure) {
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
                    "adding a notification failed: \(cases: failure), code \((error as NSError).code, privacy: .public)")
                resumer.resume(throwing: failure)
            }
        }
    }

    /// How often `awaitListing()` reads the delivered list while adds wait to be listed.
    static let listingPoll: Duration = .milliseconds(50)

    /// Returns once the center lists every add of this process (or the grace of `UnlistedAdds` has passed for it), or
    /// when the calling task is cancelled, reading the delivered list every `listingPoll`.
    package func awaitListing() async {
        while unlisted.count > 0 {
            _ = try? await delivered()
            guard unlisted.count > 0 else {
                return
            }
            do {
                try await clock.sleep(for: Self.listingPoll)
            } catch {
                return
            }
        }
    }

    /// Returns once the center lists this process's earlier add of `identifier`, or that add is older than the grace, or
    /// at once when there is none: macOS drops a notification replaced before it lists the first add, the replacement
    /// with it (C-221: a catch-up summary given again 0.1 s after its first add was never shown), so a replacement waits.
    private func awaitListing(of identifier: NotificationIdentifier) async {
        while unlisted.awaitsListing(identifier, at: clock.now) {
            _ = try? await delivered()
            guard unlisted.awaitsListing(identifier, at: clock.now) else {
                return
            }
            do {
                try await clock.sleep(for: Self.listingPoll)
            } catch {
                return
            }
        }
    }

    /// Removes delivered notifications, and requests still waiting for their delay, by identifier.
    package func remove(_ identifiers: [NotificationIdentifier]) async {
        guard !identifiers.isEmpty else {
            return
        }
        unlisted.removed(identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers.map(\.rawValue))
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

/// A bundle's notification permission (PN 1.8.1, F-PN20): read from its center at each call, never cached, and asked
/// for, which shows the system prompt while the permission is `notDetermined`, only by the shipping app. A bundle
/// assembled for a test suite never asks (no test raises a permission prompt, docs/TESTING.md section 2 "Devices"): it
/// answers from the permission as it stands, granted only while authorised, which the owner's one-time setup gives.
/// `UserNotificationPresenter` reads and asks only through this, over its bundle's `UNUserNotificationCenter`.
///
/// ```swift
/// let permission = NotificationPermission(of: .main, center: CenterPermission(.current()))
/// let outcome = await permission.request()   // a suite bundle: from the permission as it stands, nothing asked
/// ```
package struct NotificationPermission {
    /// Whether the bundle may ask: only the shipping app's sounds do (`NotificationSounds.asksForPermission`).
    package let sounds: NotificationSounds
    /// Where the permission is read and asked for.
    private let center: any NotificationPermissionCenter
    /// Whether this process asked again for the options a decided permission never recorded (the Dock badge).
    private let addedOptions = AddedOptionsRequest()

    /// The permission of the process whose main bundle is `bundle`, over `center`.
    package init(of bundle: Bundle, center: any NotificationPermissionCenter) {
        sounds = NotificationSounds(of: bundle)
        self.center = center
    }

    /// The permission, read now. In the shipping app, a permission the person already allowed but whose Dock badge macOS
    /// never recorded (an account allowed while Fabric asked for alerts and sounds alone, before 2026-11-28) is asked
    /// again once per process through `request()`: macOS shows its prompt only while the permission is undecided, so
    /// this asks nothing of the person, and it answers at once. A suite bundle never asks; its badge comes with the
    /// owner's one grant to the test identity, whose request carries the badge (E11).
    package func read() async -> PresenterAuthorization {
        let standing = await center.standing()
        switch standing {
        case .authorized, .alertsOff:
            let badge = await center.badgeSetting()
            if addedOptions.noteOnce() {
                Log.notifications.notice("the Dock badge is \(badge.rawValue, privacy: .public) for this permission")
            }
            if badge == .neverAsked, sounds.asksForPermission, addedOptions.claim() {
                Log.notifications.notice("the Dock badge was never asked for; asking again for every option, which shows no prompt")
                let outcome = await request()
                Log.notifications.notice("the request for the Dock badge answered \(cases: outcome)")
            }
        case .denied, .notDetermined:
            break
        }
        return standing
    }

    /// Asks for alerts and sounds in the shipping app (F-PN20); a suite bundle reads the permission instead and answers
    /// from it as it stands (`standingAnswer`), asking nothing.
    package func request() async -> AuthorizationRequestOutcome {
        guard sounds.asksForPermission else {
            Log.notifications.notice("a suite bundle never asks for the notification permission; it reads it")
            return Self.standingAnswer(await center.standing())
        }
        let options = sounds.authorizationOptions
        // The alert waits for the person, who may not answer before the process quits: the wait ends at once when the
        // asking task is cancelled, so no Quit, log out, restart or stop of the background part waits for the alert.
        return await ExternalWait.wait(on: "notify.center.request", endingOnCancelWith: .abandoned) {
            (resumer: TrackedResumer<AuthorizationRequestOutcome, Never>) in
            center.ask(for: options) { outcome in
                resumer.resume(returning: outcome)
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
}

/// The Dock badge's setting for a bundle's notifications, as macOS records it.
package enum BadgeSetting: String, Sendable, Equatable {
    /// The badge shows.
    case on
    /// The person, or macOS, switched it off.
    case off
    /// Never asked for (`notSupported`): Fabric asked without the badge.
    case neverAsked
}

/// Whether a process already asked again for the options a decided permission never recorded: once per process, shared
/// by every copy of its `NotificationPermission`.
final class AddedOptionsRequest: Sendable {
    /// Whether the request was made.
    private let made = Mutex(false)
    /// Whether the badge setting was logged.
    private let noted = Mutex(false)

    /// True the first time only: the badge setting is logged once per process.
    func noteOnce() -> Bool {
        noted.withLock { noted in
            defer { noted = true }
            return !noted
        }
    }

    /// True the first time only.
    func claim() -> Bool {
        made.withLock { made in
            defer { made = true }
            return !made
        }
    }
}

/// Where a bundle's notification permission is read and asked for: the bundle's `UNUserNotificationCenter`
/// (`CenterPermission`), a recorder in tests.
package protocol NotificationPermissionCenter {
    /// The permission as it stands.
    func standing() async -> PresenterAuthorization
    /// The Dock badge's setting as macOS records it: on, off, or never asked for (`notSupported`).
    func badgeSetting() async -> BadgeSetting
    /// Asks the user to allow `options`, showing the system prompt while the permission is `notDetermined`; `answer` is
    /// called once, when the person answered (or at once when the permission is already decided), on any thread. The
    /// caller's wait for it ends on cancellation (`NotificationPermission.request()`), so `answer` may come after nobody
    /// waits any more, or never.
    func ask(for options: UNAuthorizationOptions, answer: @escaping @Sendable (AuthorizationRequestOutcome) -> Void)
}

/// A denied or undecided permission in an isolated app. A request has no system effects.
private struct SuitePermissionCenter: NotificationPermissionCenter {
    let value: PresenterAuthorization

    init?(_ name: String?) {
        switch name {
        case "denied": value = .denied
        case "notDetermined": value = .notDetermined
        default: return nil
        }
    }

    func standing() async -> PresenterAuthorization { value }
    func badgeSetting() async -> BadgeSetting { .off }
    func ask(for options: UNAuthorizationOptions, answer: @escaping @Sendable (AuthorizationRequestOutcome) -> Void) {
        answer(.notGranted)
    }
}

/// The permission of the bundle's `UNUserNotificationCenter`, each answer an `ExternalWait` over its completion
/// handler (backbone 3.7, CR-W13-19). The one place Fabric's roles ask the center for the permission.
package struct CenterPermission: NotificationPermissionCenter {
    /// The bundle's notification center.
    private let center: UNUserNotificationCenter

    /// The permission of `center`.
    package init(_ center: UNUserNotificationCenter) {
        self.center = center
    }

    /// Reads `notificationSettings()`.
    package func standing() async -> PresenterAuthorization {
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

    /// Reads `notificationSettings()`' badge setting.
    package func badgeSetting() async -> BadgeSetting {
        let center = center
        return await ExternalWait.wait(on: "notify.center.badge") { (resumer: TrackedResumer<BadgeSetting, Never>) in
            center.getNotificationSettings { settings in
                let setting: BadgeSetting =
                    switch settings.badgeSetting {
                    case .enabled: .on
                    case .disabled: .off
                    case .notSupported: .neverAsked
                    @unknown default: .neverAsked
                    }
                resumer.resume(returning: setting)
            }
        }
    }

    /// Asks the center for `options`; `answer` gets the center's reply.
    package func ask(for options: UNAuthorizationOptions, answer: @escaping @Sendable (AuthorizationRequestOutcome) -> Void) {
        center.requestAuthorization(options: options) { granted, error in
            guard let error else {
                answer(granted ? .granted : .notGranted)
                return
            }
            Log.notifications.error("the notification permission request failed: code \((error as NSError).code, privacy: .public)")
            answer(.failed)
        }
    }
}

/// Why the presenter cannot be created.
package enum PresenterSetupError: Error, Sendable, Equatable {
    /// The process does not run from an application bundle, so UserNotifications is unavailable.
    case notInAnApplicationBundle
}
