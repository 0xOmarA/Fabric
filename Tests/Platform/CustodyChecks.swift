import Foundation
import Testing

extension PlatformChecks {
    /// One code identity for both roles across rebuilds: notification permission and the login-keychain item the
    /// UI role created (PN-P5; EI K12, K13).
    ///
    /// Weaker oracle for every Keychain read: the probe may not hold an out-pointer (backbone 1.6), so a read is a
    /// data-requesting `SecItemCopyMatching` whose result is discarded and only its status is observed; the owner,
    /// who is present, also observes that no Keychain dialog appears.
    @Suite final class Custody {
        /// The scratch bundle of this check.
        let bundle: ScratchBundle

        /// Assembles a fresh scratch bundle.
        init() throws {
            bundle = try ScratchBundle.assemble()
        }

        /// Unregisters and cleans up whatever the check left behind.
        deinit {
            bundle.tearDown()
        }

        /// PN-P5 (F-PN12, F-PN13): the launchd-spawned headless role reads `.authorized`, posts, and reads the item
        /// the UI role created through LaunchServices, before and after a rebuild and re-sign.
        @Test func headlessRoleSharesPermissionAndKeychainAcrossRebuilds() async throws {
            // Arrange
            let roles = try await bundle.startBothRoles()
            let created = try await bundle.perform("keychain", on: .app, argument: "create")

            // Act
            let before = try await Self.headlessObservations(bundle, posting: "pn-p5-before")
            let restarted = try await bundle.rebuildAndRestart(after: roles)
            let after = try await Self.headlessObservations(bundle, posting: "pn-p5-after")
            _ = try await bundle.perform("remove", on: .app, argument: "pn-p5-before")
            _ = try await bundle.perform("remove", on: .app, argument: "pn-p5-after")
            try PlatformSuite.recordFacts("PN-P5", before.merging(after.mapKeys { "rebuilt." + $0 }) { current, _ in current })

            // Assert
            #expect(try created.value("status") == "0")
            #expect(try roles.agent.value("buildID") != restarted.agent.value("buildID"))
            #expect(before == ["authorization": "authorized", "post": "posted", "keychainRead": "0"])
            #expect(after == ["authorization": "authorized", "post": "posted", "keychainRead": "0"])
        }

        /// EI K12: the launchd-spawned headless role updates the item the UI role created (`SecItemUpdate` status
        /// 0, as `CustodyMirror` writes the watermark), before and after a rebuild, and the UI role still reads it
        /// afterwards.
        @Test func headlessRoleUpdatesAppKeychainItemSilently() async throws {
            // Arrange
            let roles = try await bundle.startBothRoles()
            let created = try await bundle.perform("keychain", on: .app, argument: "create")

            // Act
            let before = try await bundle.perform("keychain", on: .agent, argument: "update")
            let restarted = try await bundle.rebuildAndRestart(after: roles)
            let after = try await bundle.perform("keychain", on: .agent, argument: "update")
            let readByApp = try await bundle.perform("keychain", on: .app, argument: "read")
            try PlatformSuite.recordFacts(
                "EI-K12-update",
                ["before": try before.value("status"), "after": try after.value("status"), "appRead": try readByApp.value("status")])

            // Assert
            #expect(try created.value("status") == "0")
            #expect(before.pid == roles.agent.pid)
            #expect(after.pid == restarted.agent.pid)
            #expect(try before.value("status") == "0")
            #expect(try after.value("status") == "0")
            #expect(try readByApp.value("status") == "0")
        }

        /// EI K13: the bundle's executable launched directly from the development shell reads the item silently;
        /// a write through LaunchServices succeeds; whether a shell-launched write succeeds is recorded (backbone
        /// F24), since tests write only through LaunchServices whatever it shows.
        @Test func shellLaunchedProcessReadsButTestsWriteThroughLaunchServices() async throws {
            // Arrange
            try bundle.openInterface()
            let interface = try await bundle.awaitLaunch(of: .app)
            let created = try await bundle.perform("keychain", on: .app, argument: "create")
            _ = try await bundle.perform("quit", on: .app)
            let shell = String(getpid())

            // Act
            let shellRead = try bundle.runFromShell("keychain-read")
            let readRecord = try await Self.oneShot(bundle, "keychain-read", parent: shell)
            let shellWrite = try bundle.runFromShell("keychain-write")
            let shellWriteRecord = try await Self.oneShot(bundle, "keychain-write", parent: shell)
            try bundle.runThroughLaunchServices("keychain-cleanup")
            try bundle.runThroughLaunchServices("keychain-write")
            let servicesWrite = try await Self.oneShot(bundle, "keychain-write", parent: "1")
            try PlatformSuite.recordFacts(
                "EI-K13",
                [
                    "shellRead": try readRecord.value("status"), "shellWrite": try shellWriteRecord.value("status"),
                    "launchServicesWrite": try servicesWrite.value("status"),
                ])

            // Assert
            #expect(interface.role == .app)
            #expect(try created.value("status") == "0")
            #expect(shellRead.status == 0)
            #expect(shellWrite.status == 0)
            #expect(try readRecord.value("status") == "0")
            #expect(Int32(try shellWriteRecord.value("status")) != nil)
            #expect(try servicesWrite.value("status") == "0")
        }

        /// The headless role's permission, a post and a custody read, by observation name.
        private static func headlessObservations(
            _ bundle: ScratchBundle, posting identifier: String
        ) async throws -> [String: String] {
            let authorization = try await bundle.perform("authorization", on: .agent)
            let post = try await bundle.perform("post", on: .agent, argument: identifier)
            let read = try await bundle.perform("keychain", on: .agent, argument: "read")
            return [
                "authorization": try authorization.value("authorization"), "post": try post.value("outcome"),
                "keychainRead": try read.value("status"),
            ]
        }

        /// The one-shot record of `probe` whose parent pid is `parent`.
        private static func oneShot(_ bundle: ScratchBundle, _ probe: String, parent: String) async throws -> ProbeRecord {
            try await bundle.awaitRecord("one-shot \(probe) with parent \(parent)", timeout: .seconds(10)) {
                $0.kind == .oneShotResult && $0.values["probe"] == probe && $0.values["ppid"] == parent
            }
        }
    }
}

extension Dictionary where Key == String {
    /// The same values under transformed keys (keys must stay unique).
    fileprivate func mapKeys(_ transform: (String) -> String) -> [String: Value] {
        Dictionary(uniqueKeysWithValues: map { (transform($0.key), $0.value) })
    }
}
