import FabricTestChannel
import Foundation
import Testing

extension PlatformChecks {
    /// The one notification permission of the bundle: the headless role shares the UI role's (PN-M8, W0-5), and losing
    /// and regaining it reaches both roles (PN-D11), with the settings handled by `FabricTestDriver`. No check asks for
    /// the permission: only the owner's one-time setup command does (product owner 2026-11-09).
    @Suite final class Permission {
        /// The interface driver.
        let driver: TestDriver
        /// The bundles this check assembled, torn down at the end.
        private let assembled: AssembledBundles

        /// Connects to the run's driver.
        init() throws {
            driver = try TestDriver.connect()
            assembled = AssembledBundles()
        }

        /// Restores the notification settings, then unregisters and cleans up every bundle.
        deinit {
            PlatformSuite.restoreSettings(using: driver)
            assembled.bundles.forEach { $0.tearDown() }
        }

        /// PN-M8 (W0-5): the headless role shares the notification permission the UI role holds. No check asks for the
        /// permission or raises its prompt (product owner 2026-11-09): the check reads the current authorization of
        /// both roles of the scratch identifier; while it is not determined or denied it records "not granted" and is
        /// skipped, naming the owner's one-time setup command (step 4 of Tests/Platform/ManualChecks.md). Granted, both
        /// roles read `authorized` and the headless role posts.
        @Test(.showsSystemNotificationUI, .registersABackgroundItem) func headlessRoleSharesTheGrantedNotificationPermission() async throws {
            // Arrange
            let bundle = try assembled.add(ScratchBundle.assemble())
            _ = try await bundle.startBothRoles(authorization: .leaveUndecided)
            let facts = try FactRecord("PN-M8")
            try facts.note("bundleIdentifier", bundle.identity.bundleIdentifier)
            let interface = try await facts.note("interface", bundle.perform("authorization", on: .app).value("authorization"))
            let headless = try await facts.note("headless", bundle.perform("authorization", on: .agent).value("authorization"))
            guard interface == "authorized" || headless == "authorized" else {
                try facts.note("outcome", "not granted")
                try facts.finish()
                try Test.cancel("not granted: \(bundle.identity.bundleIdentifier) reads \(interface); the owner's one-time step 4 is in Tests/Platform/ManualChecks.md")
            }

            // Act
            let post = try await facts.note("headlessPost", bundle.perform("post", on: .agent, argument: bundle.notification("pn-m8")).values)
            try facts.finish()

            // Assert
            #expect(interface == "authorized")
            #expect(headless == interface)
            #expect(post["outcome"] == "posted")
        }

        /// PN-M9 (PN-D11, permission loss and regain): "Allow notifications" switched off in System Settings is read as
        /// `denied` by both roles and a post from the headless role is recorded; switched on again, both read
        /// `authorized` and the headless role posts. The two roles always read the same status.
        @Test(.opensSystemSettingsOrControlCenter, .showsSystemNotificationUI, .registersABackgroundItem, .takesFocus) func permissionLossAndRegainReachBothRolesAlike() async throws {
            // Arrange
            let facts = try FactRecord("PN-M9")
            let bundle = try assembled.add(ScratchBundle.assemble())
            _ = try await bundle.startBothRoles()

            // Act
            let off = try driver.change(.setNotificationSetting(app: bundle.appReference, setting: .allowNotifications(.off)))
            let lost = try await facts.note(
                "lost", PermissionSnapshot.take(bundle, posting: bundle.notification("pn-permission-lost")) { $0 != "authorized" })
            let on = try driver.change(.setNotificationSetting(app: bundle.appReference, setting: .allowNotifications(.on)))
            let regained = try await facts.note(
                "regained", PermissionSnapshot.take(bundle, posting: bundle.notification("pn-permission-regained")) { $0 == "authorized" })
            try facts.finish()

            // Assert
            #expect(off.current == .notification(app: bundle.appReference, setting: .allowNotifications(.off)))
            #expect(on.current == .notification(app: bundle.appReference, setting: .allowNotifications(.on)))
            #expect(lost.headless == lost.interface)
            #expect(lost.headless != "authorized")
            #expect(regained.headless == "authorized")
            #expect(regained.interface == "authorized")
            #expect(regained.headlessPost == "posted")
        }
    }
}

/// The bundles a check assembled, so its `deinit` tears every one of them down.
final class AssembledBundles {
    /// The bundles, in order of assembly.
    private(set) var bundles: [ScratchBundle] = []

    /// Remembers `bundle` and returns it.
    func add(_ bundle: ScratchBundle) -> ScratchBundle {
        bundles.append(bundle)
        return bundle
    }
}

/// Both roles' notification permission and a headless post at one moment.
struct PermissionSnapshot: Encodable {
    /// The headless role's authorization status.
    let headless: String
    /// The UI role's authorization status.
    let interface: String
    /// The outcome of the headless role's post (`posted` or `failed`).
    let headlessPost: String

    /// The longest a snapshot waits for System Settings' change to reach both roles.
    static let settleBound: Duration = .seconds(20)

    /// Reads both statuses until both are `settled` (System Settings' change has reached both roles) or
    /// `settleBound` has passed, then posts from the headless role and removes the posted notification again. A change
    /// that never arrives leaves the last readings, which the check's expectations then name.
    static func take(
        _ bundle: ScratchBundle, posting notification: String, settled: (String) -> Bool
    ) async throws(PlatformCheckError) -> PermissionSnapshot {
        let deadline = ContinuousClock.now + settleBound
        var headless = try await bundle.perform("authorization", on: .agent).value("authorization")
        var interface = try await bundle.perform("authorization", on: .app).value("authorization")
        while !(settled(headless) && settled(interface)), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(250))
            headless = try await bundle.perform("authorization", on: .agent).value("authorization")
            interface = try await bundle.perform("authorization", on: .app).value("authorization")
        }
        let post = try await bundle.perform("post", on: .agent, argument: notification).value("outcome")
        _ = try await bundle.perform("remove", on: .app, argument: notification)
        return PermissionSnapshot(headless: headless, interface: interface, headlessPost: post)
    }
}
