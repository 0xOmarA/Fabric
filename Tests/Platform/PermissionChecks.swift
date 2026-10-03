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
            _ = try? driver.restoreAll()
            assembled.bundles.forEach { $0.tearDown() }
        }

        /// PN-M8 (W0-5): with the permission never decided, the headless role's own request is made first and whether a
        /// prompt appears for it is recorded (designed: none, the request fails, PN 1.8.1), with its decision and the
        /// outcome of a post; then the UI role's request shows the prompt, the driver allows it, and the headless role
        /// reads the shared permission as authorised. macOS cannot forget a decision through any interface (the driver
        /// reports `notOffered`), so the bundle is assembled under a fresh identifier.
        @Test func onlyTheInterfaceRolesRequestNeedsToPromptAndTheHeadlessRoleSharesTheAnswer() async throws {
            // Arrange
            let removal = try driver.removeNotificationSettings(of: ScratchBundle.standardReference)
            let bundle = try assembled.add(ScratchBundle.assemble(removal == .removed ? .standard : .fresh()))
            let roles = try await bundle.startBothRoles(authorization: .leaveUndecided)
            _ = try await bundle.perform("quit", on: .app)
            _ = await Processes.awaitExit(of: roles.interface.pid, within: .seconds(10))
            let before = try await bundle.perform("authorization", on: .agent).value("authorization")

            // Act
            let headlessToken = bundle.send("requestAuthorization", to: .agent)
            let headlessPrompt = try driver.answerPermissionPrompt(
                appName: bundle.identity.displayName, answer: .allow, timeout: .seconds(10))
            let headlessDecision = try await bundle.awaitResult(of: headlessToken, "requestAuthorization on agent", timeout: .seconds(20))
            let headlessPost = try await bundle.perform("post", on: .agent, argument: "pn-m8")
            try bundle.openInterface()
            _ = try await bundle.awaitLaunch(of: .app, excluding: [roles.interface.pid])
            let interfaceToken = bundle.send("requestAuthorization", to: .app)
            let interfacePrompt = try driver.answerPermissionPrompt(
                appName: bundle.identity.displayName, answer: .allow, timeout: .seconds(15))
            let interfaceDecision = try await bundle.awaitResult(of: interfaceToken, "requestAuthorization on app", timeout: .seconds(20))
            let after = try await bundle.perform("authorization", on: .agent).value("authorization")
            try PlatformSuite.recordFacts(
                "PN-M8",
                PromptFacts(
                    bundleIdentifier: bundle.identity.bundleIdentifier, settingsRemoval: removal, before: before,
                    headlessPrompt: headlessPrompt, headlessDecision: headlessDecision.values,
                    headlessPost: headlessPost.values, interfacePrompt: interfacePrompt,
                    interfaceDecision: interfaceDecision.values, headlessAfter: after))

            // Assert
            #expect(before == "notDetermined")
            #expect(headlessPrompt != .noPrompt || headlessDecision.values["decision"] == "notGranted")
            #expect(interfacePrompt != .noPrompt || headlessPrompt != .noPrompt)
            #expect(interfaceDecision.values["decision"] == "granted")
            #expect(after == "authorized")
        }

        /// PN-M9 (PN-D11, permission loss and regain): "Allow notifications" switched off in System Settings is read as
        /// `denied` by both roles and a post from the headless role is recorded; switched on again, both read
        /// `authorized` and the headless role posts. The two roles always read the same status.
        @Test func permissionLossAndRegainReachBothRolesAlike() async throws {
            // Arrange
            let bundle = try assembled.add(ScratchBundle.assemble())
            _ = try await bundle.startBothRoles()

            // Act
            let off = try driver.change(.setNotificationSetting(app: bundle.appReference, setting: .allowNotifications(.off)))
            let lost = try await PermissionSnapshot.take(bundle, posting: "pn-permission-lost")
            let on = try driver.change(.setNotificationSetting(app: bundle.appReference, setting: .allowNotifications(.on)))
            let regained = try await PermissionSnapshot.take(bundle, posting: "pn-permission-regained")
            _ = try await bundle.perform("remove", on: .app, argument: "pn-permission-regained")
            try PlatformSuite.recordFacts("PN-M9", PermissionLossFacts(lost: lost, regained: regained))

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

/// The standard bundle as the notification settings name it.
extension ScratchBundle {
    /// The standard scratch bundle as System Settings > Notifications lists it.
    static let standardReference = AppReference(
        name: ScratchIdentity.standard.displayName, bundleIdentifier: ScratchIdentity.standard.bundleIdentifier)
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

    /// Reads both statuses (allowing two seconds for System Settings' change to arrive) and posts from the headless
    /// role.
    static func take(_ bundle: ScratchBundle, posting notification: String) async throws -> PermissionSnapshot {
        try await Task.sleep(for: .seconds(2))
        let headless = try await bundle.perform("authorization", on: .agent).value("authorization")
        let interface = try await bundle.perform("authorization", on: .app).value("authorization")
        let post = try await bundle.perform("post", on: .agent, argument: notification).value("outcome")
        return PermissionSnapshot(headless: headless, interface: interface, headlessPost: post)
    }
}

/// PN-M8's recorded facts.
struct PromptFacts: Encodable {
    /// The identifier the check used (the standard one only if its settings could be removed).
    let bundleIdentifier: String
    /// Whether macOS let the driver remove the standard identifier's notification settings.
    let settingsRemoval: RemovalOutcome
    /// The headless role's status before any request.
    let before: String
    /// Whether a prompt appeared for the headless role's request.
    let headlessPrompt: PromptSighting
    /// The headless role's request record.
    let headlessDecision: [String: String]
    /// The headless role's post right after.
    let headlessPost: [String: String]
    /// Whether a prompt appeared for the UI role's request.
    let interfacePrompt: PromptSighting
    /// The UI role's request record.
    let interfaceDecision: [String: String]
    /// The headless role's status at the end.
    let headlessAfter: String
}

/// The permission-loss facts.
struct PermissionLossFacts: Encodable {
    /// With "Allow notifications" off.
    let lost: PermissionSnapshot
    /// With it on again.
    let regained: PermissionSnapshot
}
