import FabricTestChannel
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
            PlatformSuite.restoreSettings(using: driver)
            bundle.tearDown()
        }

        /// PN-M6: first a control post from each role with the default alert style must show a banner, so the driver
        /// demonstrably sees this bundle's banners; then, with Do Not Disturb on, and then with quiet delivery (alert
        /// style None, which macOS 27 shows as "Desktop" off, and no sound), a notification from each role: records
        /// whether a banner appeared and whether the delivered list still lists it. A Focus other than Do Not Disturb
        /// that is active is the owner's: the driver never switches it, so the Do Not Disturb trials are left out and
        /// that is recorded (`focusAtStart`, `doNotDisturb`), while the controls and quiet delivery still run.
        @Test(.opensSystemSettingsOrControlCenter, .showsSystemNotificationUI, .registersABackgroundItem, .takesFocus) func focusAndQuietDeliveryAreRecordedForBothRoles() async throws {
            // Arrange
            let facts = try FactRecord("PN-M6")
            _ = try await bundle.startBothRoles()
            let focusAtStart = try facts.note("focusAtStart", driver.readFocus())
            let controls = try await [ProbeRole.agent, .app].sequentialMap { role throws(PlatformCheckError) in
                try facts.append(
                    "control",
                    await QuietTrial.run(
                        role, notification: bundle.notification("pn-m6-control-\(role.rawValue)"), bundle: bundle,
                        driver: driver))
            }

            // Act
            let doNotDisturb = try await facts.note("doNotDisturb", doNotDisturbTrials(from: focusAtStart))
            let styleNone = try driver.change(.setNotificationSetting(app: bundle.appReference, setting: .alertStyle(.none)))
            let soundOff = try driver.change(.setNotificationSetting(app: bundle.appReference, setting: .playSound(.off)))
            let quietly = try await [ProbeRole.agent, .app].sequentialMap { role throws(PlatformCheckError) in
                try facts.append(
                    "quietDelivery",
                    await QuietTrial.run(
                        role, notification: bundle.notification("pn-m6-quiet-\(role.rawValue)"), bundle: bundle,
                        driver: driver))
            }
            let restored = try facts.note("restore", driver.restoreAll())
            try facts.finish()

            // Assert
            #expect(controls.allSatisfy { $0.banner != .notSeen })
            #expect(doNotDisturb.isConsistent(with: focusAtStart))
            #expect(styleNone.current == .notification(app: bundle.appReference, setting: .alertStyle(.none)))
            #expect(soundOff.current == .notification(app: bundle.appReference, setting: .playSound(.off)))
            #expect((controls + doNotDisturb.observations + quietly).allSatisfy { $0.post == .posted })
            #expect(restored.remaining.isEmpty)
        }

        /// The Do Not Disturb part of PN-M6: switched on, a post from each role, switched off again; left out while the
        /// owner's own Focus is active.
        private func doNotDisturbTrials(from start: FocusObservation) async throws(PlatformCheckError) -> DoNotDisturbTrials {
            switch start {
            case .otherFocusActive:
                return .notSwitched
            case .state:
                let cleared = try driver.change(.setFocus(state: .off))
                let on = try driver.change(.setFocus(state: .doNotDisturb))
                let observations = try await [ProbeRole.agent, .app].sequentialMap { role throws(PlatformCheckError) in
                    try await QuietTrial.run(
                        role, notification: bundle.notification("pn-m6-focus-\(role.rawValue)"), bundle: bundle,
                        driver: driver)
                }
                let off = try driver.change(.setFocus(state: .off))
                return .switched(DoNotDisturbRun(cleared: cleared, on: on, observations: observations, off: off))
            }
        }

        /// PN-M7 (W0-10): with "Show in Notification Center" off, a notification's banner is shown and goes away;
        /// records whether `deliveredNotifications()` still lists it afterwards (either answer is designed). The banner
        /// must be seen, or its disappearance would prove nothing.
        @Test(.opensSystemSettingsOrControlCenter, .showsSystemNotificationUI, .registersABackgroundItem, .takesFocus) func deliveredListAfterTheBannerWithNotificationCenterOffIsRecorded() async throws {
            // Arrange
            let facts = try FactRecord("W0-10")
            _ = try await bundle.startBothRoles()
            let off = try facts.note(
                "settingChange",
                driver.change(.setNotificationSetting(app: bundle.appReference, setting: .showInNotificationCenter(.off))))
            let identifier = bundle.notification("pn-m7")

            // Act
            let post = try await bundle.perform("post", on: .agent, argument: identifier)
            let banner = try facts.note("banner", driver.sighting(bundle.match(identifier), scope: .banner, timeout: .seconds(10)))
            let disappearance = try facts.note(
                "disappearance", driver.bannerDisappearance(bundle.match(identifier), timeout: .seconds(40)))
            let listed = try await Self.delivered(by: .app, in: bundle).contains(identifier)
            try facts.note("deliveredAfterBanner", listed ? DeliveredAfterBanner.stillListed : .emptied)
            let restored = try facts.note("restore", driver.restoreAll())
            try facts.finish()

            // Assert
            #expect(off.current == .notification(app: bundle.appReference, setting: .showInNotificationCenter(.off)))
            #expect(try post.value("outcome") == "posted")
            #expect(banner != .notSeen)
            #expect(disappearance == .disappeared)
            #expect(restored.restored.contains(off.previous))
            #expect(restored.remaining.isEmpty)
        }

        /// The delivered identifiers as listed by `role`.
        static func delivered(by role: ProbeRole, in bundle: ScratchBundle) async throws(PlatformCheckError) -> Set<String> {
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
    ) async throws(PlatformCheckError) -> QuietObservation {
        let post = try await bundle.perform("post", on: role, argument: notification)
        let banner = try driver.sighting(bundle.match(notification), scope: .banner, timeout: .seconds(6))
        let listed = try await PlatformChecks.NotificationSettings.delivered(by: .app, in: bundle).contains(notification)
        _ = try await bundle.perform("remove", on: .app, argument: notification)
        return QuietObservation(
            role: role, notification: notification, post: post.values["outcome"] == "posted" ? .posted : .failed,
            banner: banner, delivered: listed ? .listed : .notListed)
    }
}

/// Whether the delivered list kept a notification after its banner.
enum DeliveredAfterBanner: String, Encodable {
    /// Still listed.
    case stillListed
    /// No longer listed.
    case emptied
}

/// The Do Not Disturb trials of PN-M6.
enum DoNotDisturbTrials: Encodable {
    /// Do Not Disturb was switched on, posted under and switched off.
    case switched(DoNotDisturbRun)
    /// The owner's own Focus was active, which the driver never switches, so no trial ran.
    case notSwitched

    /// The posts made under Do Not Disturb.
    var observations: [QuietObservation] {
        switch self {
        case .switched(let run): run.observations
        case .notSwitched: []
        }
    }

    /// Whether the trials match the Focus found at the start: left out exactly when another Focus was active, and
    /// when they ran, Do Not Disturb went on and off as asked.
    func isConsistent(with start: FocusObservation) -> Bool {
        switch (self, start) {
        case (.notSwitched, .otherFocusActive): true
        case (.switched(let run), .state):
            run.cleared.current == .focus(state: .off) && run.on.current == .focus(state: .doNotDisturb)
                && run.off.current == .focus(state: .off) && run.observations.count == 2
        case (.notSwitched, .state), (.switched, .otherFocusActive): false
        }
    }
}

/// One run of the Do Not Disturb trials.
struct DoNotDisturbRun: Encodable {
    /// Switching any Do Not Disturb left on off first.
    let cleared: SettingChange
    /// Switching it on.
    let on: SettingChange
    /// The posts under it, one per role.
    let observations: [QuietObservation]
    /// Switching it off again.
    let off: SettingChange
}
