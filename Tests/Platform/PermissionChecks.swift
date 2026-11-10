import Foundation
import Testing

extension PlatformChecks {
    /// The one notification permission of the bundle: who can ask for it (PN-M8, W0-5) and how losing and regaining it
    /// reaches both roles (PN-D11), with the prompt and the settings handled by `FabricTestDriver`.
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

        /// PN-M8 (W0-5), once per machine: with the permission never decided, the headless role's own request is made
        /// first and whether a prompt appears for it is recorded (designed: none, the request fails or never answers,
        /// PN 1.8.1), with its decision (waited for 20 s; no answer is recorded as such, and whether it answers once
        /// the UI role's request is decided) and the outcome of a post; then the UI role's request shows the prompt,
        /// the driver allows it, and the headless role reads the shared permission as authorised. The headless role's
        /// `notDetermined` reading before the request is the proof that its command channel works, so a missing answer
        /// is the platform's. Without a prompt the headless request must never come back granted. macOS cannot forget a
        /// decision, so the check uses its own fixed identifier (`ScratchIdentity.permission`) and runs only while its
        /// machine-wide record (`PlatformState.permissionRecord`, shared by every worktree and clone) is absent or
        /// names another identifier; the record is written before the first request, so the identifier is never asked
        /// twice and leaves at most one Notifications entry, which the check finally asks the driver to remove.
        @Test(.enabled(if: PermissionCheckRecord.isPending, "PN-M8 has run on this machine; see \(PermissionCheckRecord.path)"), .opensSystemSettingsOrControlCenter, .showsSystemNotificationUI, .registersABackgroundItem, .takesFocus)
        func onlyTheInterfaceRolesRequestNeedsToPromptAndTheHeadlessRoleSharesTheAnswer() async throws {
            // Arrange
            let bundle = try assembled.add(ScratchBundle.assemble(.permission))
            let roles = try await bundle.startBothRoles(authorization: .leaveUndecided)
            _ = try await bundle.perform("quit", on: .app)
            _ = await Processes.awaitExit(of: roles.interface.pid, within: .seconds(10))
            let before = try await bundle.perform("authorization", on: .agent).value("authorization")
            let facts = try FactRecord("PN-M8", mirroredTo: PermissionCheckRecord.file)
            try facts.note("bundleIdentifier", bundle.identity.bundleIdentifier)
            try facts.note("run", Repository.runnerDirectory.path(percentEncoded: false))
            try facts.note("before", before)

            // Act
            let headlessToken = bundle.send("requestAuthorization", to: .agent)
            let headlessPrompt = try facts.note(
                "headlessPrompt",
                driver.answerPermissionPrompt(appName: bundle.identity.displayName, answer: .allow, timeout: .seconds(10)))
            let headlessAnswer = try await bundle.optionalRecord(within: .seconds(20)) {
                $0.token == headlessToken && $0.kind == .commandResult
            }
            try facts.note("headlessDecision", headlessAnswer?.values)
            try await facts.note(
                "headlessPost", bundle.perform("post", on: .agent, argument: bundle.notification("pn-m8")).values)
            try bundle.openInterface()
            _ = try await bundle.awaitLaunch(of: .app, excluding: [roles.interface.pid])
            let interfaceToken = bundle.send("requestAuthorization", to: .app)
            let interfacePrompt = try facts.note(
                "interfacePrompt",
                driver.answerPermissionPrompt(appName: bundle.identity.displayName, answer: .allow, timeout: .seconds(15)))
            let interfaceDecision = try await facts.note(
                "interfaceDecision",
                bundle.awaitResult(of: interfaceToken, "requestAuthorization on app", timeout: .seconds(20)).values)
            let after = try await facts.note("headlessAfter", bundle.perform("authorization", on: .agent).value("authorization"))
            let lateAnswer = try await bundle.optionalRecord(within: .seconds(5)) {
                $0.token == headlessToken && $0.kind == .commandResult
            }
            try facts.note("headlessDecisionAfterInterfaceDecision", headlessAnswer == nil ? lateAnswer?.values : nil)
            try facts.note("entryRemoval", driver.removeNotificationSettings(of: bundle.appReference))
            try facts.finish()

            // Assert
            #expect(before == "notDetermined")
            #expect(headlessPrompt != .noPrompt || headlessAnswer?.values["decision"] != "granted")
            #expect(interfacePrompt != .noPrompt || headlessPrompt != .noPrompt)
            #expect(interfaceDecision["decision"] == "granted")
            #expect(after == "authorized")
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
            let lost = try await facts.note("lost", PermissionSnapshot.take(bundle, posting: bundle.notification("pn-permission-lost")))
            let on = try driver.change(.setNotificationSetting(app: bundle.appReference, setting: .allowNotifications(.on)))
            let regained = try await facts.note(
                "regained", PermissionSnapshot.take(bundle, posting: bundle.notification("pn-permission-regained")))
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

/// PN-M8's once-per-machine record: the check's facts, mirrored to `PlatformState.permissionRecord`
/// (`~/Library/Application Support/Fabric Test Driver/platform-facts-PN-M8.json`) from just before the first permission
/// request on `ScratchIdentity.permission`. The decision belongs to the Mac, so the record does too: no worktree, fresh
/// clone or deleted `build/` folder makes PN-M8 pending again. While the file exists PN-M8 is skipped, because that
/// identifier's permission has been decided and macOS cannot forget it; `scripts/test.sh platform` merges the file into
/// every later run's summary. Deleting it re-enables PN-M8, which then fails its `notDetermined` precondition unless
/// the identifier's Notifications entry is gone; moving `ScratchIdentity.permission` to a fresh identifier re-enables
/// it for that identifier.
enum PermissionCheckRecord {
    /// The record's file.
    static let file = PlatformState.permissionRecord

    /// The record's path, as the skip reason names it.
    static var path: String {
        file.path(percentEncoded: false)
    }

    /// Whether PN-M8 has not yet asked for `ScratchIdentity.permission`'s permission on this machine: no record, or a
    /// record that names another identifier (one an earlier version of the check decided) or none (the check stopped
    /// before it noted the identifier, which it does before any request).
    static var isPending: Bool {
        guard let data = FileManager.default.contents(atPath: path) else {
            return true
        }
        let recorded = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["bundleIdentifier"] as? String
        return recorded != ScratchIdentity.permission.bundleIdentifier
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

    /// Reads both statuses (allowing two seconds for System Settings' change to arrive), posts from the headless role
    /// and removes the posted notification again.
    static func take(_ bundle: ScratchBundle, posting notification: String) async throws(PlatformCheckError) -> PermissionSnapshot {
        try? await Task.sleep(for: .seconds(2))
        let headless = try await bundle.perform("authorization", on: .agent).value("authorization")
        let interface = try await bundle.perform("authorization", on: .app).value("authorization")
        let post = try await bundle.perform("post", on: .agent, argument: notification).value("outcome")
        _ = try await bundle.perform("remove", on: .app, argument: notification)
        return PermissionSnapshot(headless: headless, interface: interface, headlessPost: post)
    }
}
