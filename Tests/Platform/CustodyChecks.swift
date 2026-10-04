import Foundation
import Testing

extension PlatformChecks {
    /// One code identity for both roles across rebuilds: notification permission and the login-keychain item the
    /// UI role created (PN-P5; EI K12, K13).
    ///
    /// Weaker oracle for every Keychain read: the probe may not hold an out-pointer (backbone 1.6), so a read is a
    /// data-requesting `SecItemCopyMatching` whose result is discarded and only its status is observed, and
    /// `FabricTestDriver` reports that no Keychain or authentication dialog (`SecurityAgent`, `coreautha`,
    /// `UserNotificationCenter`) appeared on screen, which the owner used to watch for. A dialog already on screen when
    /// a check started is not the check's (`UserNotificationCenter` also draws other applications' privacy prompts,
    /// which stay until somebody answers them); it is recorded and left alone. The census itself is proven by a notice
    /// the check shows through `UserNotificationCenter` and expects to find with its text.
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
            let facts = try FactRecord("PN-P5")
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
            let facts = try FactRecord("EI-K12-update")
            let earlier = try facts.note("dialogsAlreadyShown", driver.systemDialogs())
            let roles = try await bundle.startBothRoles()
            let created = try await bundle.perform("keychain", on: .app, argument: "create")

            // Act
            let before = try await bundle.perform("keychain", on: .agent, argument: "update")
            try facts.note("before", before.values["status"])
            let restarted = try await bundle.rebuildAndRestart(after: roles)
            let after = try await bundle.perform("keychain", on: .agent, argument: "update")
            try facts.note("after", after.values["status"])
            let readByApp = try await bundle.perform("keychain", on: .app, argument: "read")
            try facts.note("appRead", readByApp.values["status"])
            let dialogs = try facts.note("dialogs", driver.systemDialogs().appeared(since: earlier))
            try facts.finish()

            // Assert
            #expect(try created.value("status") == "0")
            #expect(before.pid == roles.agent.pid)
            #expect(after.pid == restarted.agent.pid)
            #expect(try before.value("status") == "0")
            #expect(try after.value("status") == "0")
            #expect(try readByApp.value("status") == "0")
            #expect(dialogs.isEmpty)
        }

        /// EI K13: the bundle's executable launched directly from the development shell reads the item silently; a
        /// write through LaunchServices succeeds; whether a shell-launched write succeeds, fails or blocks on a
        /// Keychain dialog (terminated after 20 s) is recorded (backbone F24), since tests write only through
        /// LaunchServices whatever it shows. No Keychain dialog may stay on screen once a blocked write was terminated,
        /// because nobody is there to answer it.
        @Test func shellLaunchedProcessReadsButTestsWriteThroughLaunchServices() async throws {
            // Arrange
            let facts = try FactRecord("EI-K13")
            let earlier = try facts.note("dialogsAlreadyShown", driver.systemDialogs())
            try bundle.openInterface()
            let interface = try await bundle.awaitLaunch(of: .app)
            let created = try await bundle.perform("keychain", on: .app, argument: "create")
            _ = try await bundle.perform("quit", on: .app)
            let shell = String(getpid())

            // Act
            let shellRead = try bundle.runFromShell("keychain-read")
            let readRecord = try await Self.oneShot(bundle, "keychain-read", parent: shell)
            try facts.note("shellRead", readRecord.values["status"])
            let readDialogs = try facts.note("dialogsAfterRead", driver.systemDialogs().appeared(since: earlier))
            let shellWrite = try facts.note("shellWrite", Self.shellWrite(bundle))
            let writeDialogs = try facts.note("dialogsAfterShellWrite", Self.dialogsSettled(driver, since: earlier))
            let shellWriteRecord = try await bundle.optionalRecord(within: .seconds(5)) {
                $0.kind == .oneShotResult && $0.values["probe"] == "keychain-write" && $0.values["ppid"] == shell
            }
            try facts.note("shellWriteStatus", shellWriteRecord?.values["status"])
            try bundle.runThroughLaunchServices("keychain-cleanup")
            let servicesWrite = try bundle.runThroughLaunchServices("keychain-write")
            try facts.note("launchServicesWrite", servicesWrite.values["status"])
            try facts.finish()

            // Assert
            #expect(interface.role == .app)
            #expect(try created.value("status") == "0")
            #expect(shellRead.status == 0)
            #expect(try readRecord.value("status") == "0")
            #expect(readDialogs.isEmpty)
            #expect(writeDialogs.isEmpty)
            #expect(shellWrite == .blockedAndTerminated || shellWriteRecord.flatMap { Int32($0.values["status"] ?? "") } != nil)
            #expect(try servicesWrite.value("status") == "0")
        }

        /// The oracle of every check above: a notice this check shows through `UserNotificationCenter` (the process
        /// that draws Keychain alerts such as a missing keychain) is listed by the driver's dialog census as a window
        /// that was not there before, with the notice's text, and is gone from it once cancelled.
        @Test func dialogCensusListsANoticeUserNotificationCenterShows() throws {
            // Arrange
            let facts = try FactRecord("EI-dialog-census")
            let header = "Fabric platform check \(UUID().uuidString.prefix(8))"
            let earlier = try driver.systemDialogs()

            // Act
            let notice = try SystemNotice(header: header)
            let shown = try facts.note("shown", Self.dialogs(driver, since: earlier) { !$0.isEmpty })
            notice.cancel()
            let afterCancel = try facts.note("afterCancel", Self.dialogs(driver, since: earlier) { $0.isEmpty })
            try facts.finish()

            // Assert
            #expect(shown.contains { $0.ownerName == "UserNotificationCenter" && $0.texts.contains(header) })
            #expect(afterCancel.isEmpty)
        }

        /// The dialogs that appeared since `earlier`, polled for up to five seconds until `settled` holds.
        private static func dialogs(
            _ driver: TestDriver, since earlier: [DialogWindow], until settled: ([DialogWindow]) -> Bool
        ) throws(PlatformCheckError) -> [DialogWindow] {
            let deadline = ContinuousClock.now + .seconds(5)
            var dialogs = try driver.systemDialogs().appeared(since: earlier)
            while !settled(dialogs), ContinuousClock.now < deadline {
                Thread.sleep(forTimeInterval: 0.25)
                dialogs = try driver.systemDialogs().appeared(since: earlier)
            }
            return dialogs
        }

        /// Runs the shell-launched write; one still running after 20 s (blocked on a Keychain dialog) is terminated and
        /// reported as such. Any other failure (the executable could not start, its output could not be read) is
        /// thrown, so it can never pass for a blocked write.
        private static func shellWrite(_ bundle: ScratchBundle) throws(PlatformCheckError) -> ShellWrite {
            do {
                _ = try bundle.runFromShell("keychain-write")
                return .exited
            } catch .timedOut {
                return .blockedAndTerminated
            }
        }

        /// The Keychain and authentication dialogs that appeared since `earlier` and are still on screen once they
        /// have had five seconds to go away; empty as soon as none is shown.
        private static func dialogsSettled(
            _ driver: TestDriver, since earlier: [DialogWindow]
        ) throws(PlatformCheckError) -> [DialogWindow] {
            let deadline = ContinuousClock.now + .seconds(5)
            var dialogs = try driver.systemDialogs().appeared(since: earlier)
            while !dialogs.isEmpty, ContinuousClock.now < deadline {
                Thread.sleep(forTimeInterval: 0.5)
                dialogs = try driver.systemDialogs().appeared(since: earlier)
            }
            return dialogs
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

        /// The one-shot record of `probe` whose parent pid is `parent`.
        private static func oneShot(
            _ bundle: ScratchBundle, _ probe: String, parent: String
        ) async throws(PlatformCheckError) -> ProbeRecord {
            try await bundle.awaitRecord("one-shot \(probe) with parent \(parent)", timeout: .seconds(10)) {
                $0.kind == .oneShotResult && $0.values["probe"] == probe && $0.values["ppid"] == parent
            }
        }
    }
}

/// How the shell-launched Keychain write of EI K13 ended.
enum ShellWrite: String, Equatable, Encodable {
    /// The probe exited on its own; its record holds the `SecItemAdd` status.
    case exited
    /// The probe was still running after 20 s, blocked on a Keychain dialog, and was terminated.
    case blockedAndTerminated
}

/// A notice shown through `UserNotificationCenter` (`CFUserNotification`), the positive control of the dialog census;
/// it cancels itself after 30 s if the check never does.
struct SystemNotice {
    /// The shown notice.
    private let notification: CFUserNotification

    /// Shows a notice whose header is `header`.
    init(header: String) throws(PlatformCheckError) {
        let contents = [
            kCFUserNotificationAlertHeaderKey as String: header,
            kCFUserNotificationAlertMessageKey as String: "Shown and dismissed by the platform suite.",
        ]
        guard
            let notification = CFUserNotificationCreate(
                kCFAllocatorDefault, 30, kCFUserNotificationNoteAlertLevel, nil, contents as CFDictionary)
        else {
            throw .processFailed("UserNotificationCenter refused the notice \(header)")
        }
        self.notification = notification
    }

    /// Takes the notice off the screen.
    func cancel() {
        _ = CFUserNotificationCancel(notification)
    }
}

extension [DialogWindow] {
    /// The windows that were not among `earlier`, compared by window number.
    func appeared(since earlier: [DialogWindow]) -> [DialogWindow] {
        let known = Set(earlier.map(\.windowNumber))
        return filter { !known.contains($0.windowNumber) }
    }
}
