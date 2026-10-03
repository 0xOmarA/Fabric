import Foundation
import Testing

extension PlatformChecks {
    /// One code identity for both roles across rebuilds: notification permission and the login-keychain item the
    /// UI role created (PN-P5; EI K12, K13).
    ///
    /// Weaker oracle for every Keychain read: the probe may not hold an out-pointer (backbone 1.6), so a read is a
    /// data-requesting `SecItemCopyMatching` whose result is discarded and only its status is observed, and
    /// `FabricTestDriver` reports that no Keychain or authentication dialog (`SecurityAgent`, `coreautha`) is on
    /// screen afterwards, which the owner used to watch for.
    @Suite final class Custody {
        /// The scratch bundle of this check.
        let bundle: ScratchBundle
        /// The driver that looks for dialogs.
        let driver: TestDriver

        /// Assembles a fresh scratch bundle and connects to the run's driver.
        init() throws {
            bundle = try ScratchBundle.assemble()
            driver = try TestDriver.connect()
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
            let dialogs = try driver.systemDialogs()
            try PlatformSuite.recordFacts(
                "PN-P5",
                before.merging(after.mapKeys { "rebuilt." + $0 }) { current, _ in current }
                    .merging(["dialogs": "\(dialogs.count)"]) { current, _ in current })

            // Assert
            #expect(try created.value("status") == "0")
            #expect(try roles.agent.value("buildID") != restarted.agent.value("buildID"))
            #expect(before == ["authorization": "authorized", "post": "posted", "keychainRead": "0"])
            #expect(after == ["authorization": "authorized", "post": "posted", "keychainRead": "0"])
            #expect(dialogs.isEmpty)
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
            let dialogs = try driver.systemDialogs()
            try PlatformSuite.recordFacts(
                "EI-K12-update",
                [
                    "before": try before.value("status"), "after": try after.value("status"),
                    "appRead": try readByApp.value("status"), "dialogs": "\(dialogs.count)",
                ])

            // Assert
            #expect(try created.value("status") == "0")
            #expect(before.pid == roles.agent.pid)
            #expect(after.pid == restarted.agent.pid)
            #expect(try before.value("status") == "0")
            #expect(try after.value("status") == "0")
            #expect(try readByApp.value("status") == "0")
            #expect(dialogs.isEmpty)
        }

        /// EI K13: the bundle's executable launched directly from the development shell reads the item silently;
        /// a write through LaunchServices succeeds; whether a shell-launched write succeeds, fails or blocks on a
        /// Keychain dialog (terminated after 20 s) is recorded (backbone F24), since tests write only through
        /// LaunchServices whatever it shows.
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
            let readDialogs = try driver.systemDialogs()
            let shellWrite = Self.shellWrite(bundle)
            let shellWriteRecord = try await bundle.optionalRecord(within: .seconds(5)) {
                $0.kind == .oneShotResult && $0.values["probe"] == "keychain-write" && $0.values["ppid"] == shell
            }
            try bundle.runThroughLaunchServices("keychain-cleanup")
            try bundle.runThroughLaunchServices("keychain-write")
            let servicesWrite = try await Self.oneShot(bundle, "keychain-write", parent: "1")
            try PlatformSuite.recordFacts(
                "EI-K13",
                [
                    "shellRead": try readRecord.value("status"),
                    "shellWrite": shellWriteRecord?.values["status"] ?? shellWrite.rawValue,
                    "launchServicesWrite": try servicesWrite.value("status"), "dialogsAfterRead": "\(readDialogs.count)",
                ])

            // Assert
            #expect(interface.role == .app)
            #expect(try created.value("status") == "0")
            #expect(shellRead.status == 0)
            #expect(try readRecord.value("status") == "0")
            #expect(readDialogs.isEmpty)
            #expect(shellWrite == .blockedAndTerminated || shellWriteRecord.flatMap { Int32($0.values["status"] ?? "") } != nil)
            #expect(try servicesWrite.value("status") == "0")
        }

        /// Runs the shell-launched write; one still blocked after 20 s is terminated.
        private static func shellWrite(_ bundle: ScratchBundle) -> ShellWrite {
            do {
                _ = try bundle.runFromShell("keychain-write")
                return .exited
            } catch {
                return .blockedAndTerminated
            }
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

/// How the shell-launched Keychain write of EI K13 ended.
enum ShellWrite: String, Equatable {
    /// The probe exited on its own; its record holds the `SecItemAdd` status.
    case exited
    /// The probe was still running after 20 s, blocked on a Keychain dialog, or could not be run, and was
    /// terminated.
    case blockedAndTerminated
}
