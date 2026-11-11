import Foundation
import Testing

extension PlatformChecks {
    /// One code identity for both roles across rebuilds: the notification permission and the login-keychain item the UI
    /// role created (PN-P5), once through the direct calls of the wave-0 checks and once through FabricPlatform's
    /// `UserNotificationPresenter` and `ServiceManagementRegistration` (W10.1), which must reproduce what the direct
    /// calls recorded. The Keychain calls are the probe's own in both runs, because FabricPlatform has no Keychain
    /// adapter.
    ///
    /// Weaker oracle for the Keychain read, as in `Custody`: only the status of a data-requesting
    /// `SecItemCopyMatching` is observed, and `FabricTestDriver` reports that no Keychain or authentication dialog
    /// appeared on screen.
    @Suite struct SharedIdentity {
        /// PN-P5 (F-PN12, F-PN13): the launchd-spawned headless role reads `.authorized`, posts, and reads the item
        /// the UI role created through LaunchServices, before and after a rebuild and re-sign.
        @Test(.showsSystemNotificationUI, .mayShowAKeychainDialog, .registersABackgroundItem, .takesFocus, arguments: ProbeBackend.allCases)
        func headlessRoleSharesPermissionAndKeychainAcrossRebuilds(backend: ProbeBackend) async throws {
            // Arrange
            let bundle = try ScratchBundle.assemble(backend: backend)
            defer { bundle.tearDown() }
            let driver = try TestDriver.connect()
            let facts = try FactRecord(backend.factName("PN-P5"))
            let earlier = try facts.note("dialogsAlreadyShown", driver.systemDialogs())
            let roles = try await bundle.startBothRoles()
            let created = try await bundle.perform("keychain", on: .app, argument: "create")

            // Act
            let before = try await facts.note("before", Self.headlessObservations(bundle, posting: bundle.notification("pn-p5-before")))
            let restarted = try await bundle.rebuildAndRestart(after: roles)
            let after = try await facts.note("rebuilt", Self.headlessObservations(bundle, posting: bundle.notification("pn-p5-after")))
            let dialogs = try facts.note("dialogs", driver.systemDialogs().appeared(since: earlier))
            try facts.finish()

            // Assert
            #expect(try roles.agent.value("backend") == backend.rawValue)
            #expect(try restarted.agent.value("backend") == backend.rawValue)
            #expect(try created.value("status") == "0")
            #expect(try roles.agent.value("buildID") != restarted.agent.value("buildID"))
            #expect(before == ["authorization": "authorized", "post": "posted", "keychainRead": "0"])
            #expect(after == ["authorization": "authorized", "post": "posted", "keychainRead": "0"])
            #expect(dialogs.isEmpty)
        }

        /// The headless role's permission, a post and a custody read, by observation name; the post is removed again.
        private static func headlessObservations(
            _ bundle: ScratchBundle, posting identifier: String
        ) async throws(PlatformCheckError) -> [String: String] {
            let authorization = try await bundle.perform("authorization", on: .agent)
            let post = try await bundle.perform("post", on: .agent, argument: identifier)
            let read = try await bundle.perform("keychain", on: .agent, argument: "read")
            _ = try await bundle.perform("remove", on: .app, argument: identifier)
            return [
                "authorization": try authorization.value("authorization"), "post": try post.value("outcome"),
                "keychainRead": try read.value("status"),
            ]
        }
    }
}
