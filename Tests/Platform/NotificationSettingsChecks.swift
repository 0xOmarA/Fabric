import Foundation
import Testing

extension PlatformChecks {
    /// Notification behaviour under user settings: a Focus, quiet delivery and "Show in Notification Center" off
    /// (PN-M6, PN-M7; W0-10), switched by `FabricTestDriver` and restored afterwards. The behaviour is recorded; the
    /// design is safe in every branch (PN 1.7.9, 1.8.3), so only the steps themselves are asserted.
    @Suite final class NotificationSettings {
        /// The scratch bundle of this check.
        let bundle: ScratchBundle
        /// The interface driver.
        let driver: TestDriver

        /// Assembles a fresh scratch bundle and connects to the run's driver.
        init() throws {
            bundle = try ScratchBundle.assemble()
            driver = try TestDriver.connect()
        }

        /// Restores Do Not Disturb and the notification settings, then unregisters and cleans up.
        deinit {
            _ = try? driver.restoreAll()
            bundle.tearDown()
        }

        /// PN-M6: with Do Not Disturb on, and then with quiet delivery (alert style None, no sound), a notification
        /// from each role: records whether a banner appeared and whether the delivered list still lists it.
        @Test func focusAndQuietDeliveryAreRecordedForBothRoles() async throws {
            // Arrange
            _ = try await bundle.startBothRoles()

            // Act
            let focusOn = try driver.change(.setFocus(state: .on))
            let underFocus = try await [ProbeRole.agent, .app].sequentialMap { role in
                try await QuietTrial.run(role, notification: "pn-m6-focus-\(role.rawValue)", bundle: bundle, driver: driver)
            }
            let focusOff = try driver.change(.setFocus(state: .off))
            let styleNone = try driver.change(.setNotificationSetting(app: bundle.appReference, setting: .alertStyle(.none)))
            let soundOff = try driver.change(.setNotificationSetting(app: bundle.appReference, setting: .playSound(.off)))
            let quietly = try await [ProbeRole.agent, .app].sequentialMap { role in
                try await QuietTrial.run(role, notification: "pn-m6-quiet-\(role.rawValue)", bundle: bundle, driver: driver)
            }
            let restored = try driver.restoreAll()
            try PlatformSuite.recordFacts(
                "PN-M6", QuietFacts(focus: underFocus, quietDelivery: quietly, settingsRestored: restored))

            // Assert
            #expect(focusOn.current == .focus(state: .on))
            #expect(focusOff.current == .focus(state: .off))
            #expect(styleNone.current == .notification(app: bundle.appReference, setting: .alertStyle(.none)))
            #expect(soundOff.current == .notification(app: bundle.appReference, setting: .playSound(.off)))
            #expect((underFocus + quietly).allSatisfy { $0.post == .posted })
        }

        /// PN-M7 (W0-10): with "Show in Notification Center" off, a notification's banner is shown and goes away;
        /// records whether `deliveredNotifications()` still lists it afterwards (either answer is designed).
        @Test func deliveredListAfterTheBannerWithNotificationCenterOffIsRecorded() async throws {
            // Arrange
            _ = try await bundle.startBothRoles()
            let off = try driver.change(
                .setNotificationSetting(app: bundle.appReference, setting: .showInNotificationCenter(.off)))

            // Act
            let post = try await bundle.perform("post", on: .agent, argument: "pn-m7")
            let banner = try driver.sighting(bundle.match("pn-m7"), scope: .banner, timeout: .seconds(10))
            let disappearance = try driver.bannerDisappearance(bundle.match("pn-m7"), timeout: .seconds(40))
            let listed = try await Self.delivered(by: .app, in: bundle).contains("pn-m7")
            let restored = try driver.restoreAll()
            try PlatformSuite.recordFacts(
                "W0-10",
                NotificationCenterOffFacts(
                    banner: banner, disappearance: disappearance,
                    deliveredAfterBanner: listed ? .stillListed : .emptied, settingsRestored: restored))

            // Assert
            #expect(off.current == .notification(app: bundle.appReference, setting: .showInNotificationCenter(.off)))
            #expect(try post.value("outcome") == "posted")
            #expect(disappearance == .disappeared)
            #expect(restored >= 1)
        }

        /// The delivered identifiers as listed by `role`.
        static func delivered(by role: ProbeRole, in bundle: ScratchBundle) async throws -> Set<String> {
            let listing = try await bundle.perform("listDelivered", on: role)
            return Set(try listing.value("delivered").split(separator: ",").map(String.init))
        }
    }
}

/// One post under a quiet setting: was a banner shown, is the notification listed.
struct QuietObservation: Encodable {
    /// The posting role.
    let role: ProbeRole
    /// The notification identifier.
    let notification: String
    /// Whether the post succeeded.
    let post: PostOutcome
    /// Whether a banner appeared within six seconds.
    let banner: Sighting
    /// Whether `deliveredNotifications()` lists it.
    let delivered: DeliveredListing
}

/// Whether `UNUserNotificationCenter.add` succeeded.
enum PostOutcome: String, Encodable {
    /// It did.
    case posted
    /// It reported an error.
    case failed
}

/// Whether the delivered list holds a notification.
enum DeliveredListing: String, Encodable {
    /// It is listed.
    case listed
    /// It is not.
    case notListed
}

/// Posts one notification and observes it.
enum QuietTrial {
    /// Posts `notification` from `role` and records banner and delivered list.
    static func run(
        _ role: ProbeRole, notification: String, bundle: ScratchBundle, driver: TestDriver
    ) async throws -> QuietObservation {
        let post = try await bundle.perform("post", on: role, argument: notification)
        let banner = try driver.sighting(bundle.match(notification), scope: .banner, timeout: .seconds(6))
        let listed = try await PlatformChecks.NotificationSettings.delivered(by: .app, in: bundle).contains(notification)
        _ = try await bundle.perform("remove", on: .app, argument: notification)
        return QuietObservation(
            role: role, notification: notification, post: post.values["outcome"] == "posted" ? .posted : .failed,
            banner: banner, delivered: listed ? .listed : .notListed)
    }
}

/// PN-M6's recorded facts.
struct QuietFacts: Encodable {
    /// Posts with Do Not Disturb on.
    let focus: [QuietObservation]
    /// Posts with alert style None and no sound.
    let quietDelivery: [QuietObservation]
    /// Settings `restoreAll` put back.
    let settingsRestored: Int
}

/// Whether the delivered list kept a notification after its banner.
enum DeliveredAfterBanner: String, Encodable {
    /// Still listed.
    case stillListed
    /// No longer listed.
    case emptied
}

/// W0-10's recorded facts.
struct NotificationCenterOffFacts: Encodable {
    /// The banner as the driver saw it.
    let banner: Sighting
    /// Whether it went away.
    let disappearance: Disappearance
    /// The delivered list afterwards.
    let deliveredAfterBanner: DeliveredAfterBanner
    /// Settings `restoreAll` put back.
    let settingsRestored: Int
}
