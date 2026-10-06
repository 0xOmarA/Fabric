package import FabricRuntime
internal import FabricCore
internal import Foundation
package import ServiceManagement
internal import os

/// The background item that runs the headless role (PN 1.2.1, 1.2.3): `SMAppService.agent(plistName:)` on the
/// bundle's `Contents/Library/LaunchAgents/<id>.agent.plist`, whose `BundleProgram` is the main executable with the
/// agent argument, so the agent has the main bundle identifier and its permission (F-PN12). There is no nested
/// helper bundle and no `LoginItems` folder (F-PN11).
///
/// Every call runs off the main thread (PN Law 12). `status` only chooses between register, re-register and
/// approval; it never proves that delivery works (F-PN3). When the headless role unregisters its own job
/// (dormant because delivery is not wanted, PN 1.2.4), launchd ends the process before `unregister()` returns
/// (F-PN24), so no caller waits for that answer.
///
/// ```swift
/// let registration = ServiceManagementRegistration()
/// if await registration.status() == .notRegistered { try await registration.register() }
/// ```
package struct ServiceManagementRegistration: AgentRegistration {
    /// The launch-agent plist's file name inside `Contents/Library/LaunchAgents/`.
    package let plistName: String

    /// The item of the channel's bundle identifier (`<id>.agent.plist`, PN 1.2.1), or of another identifier (the
    /// platform suite's scratch bundle).
    package init(bundleIdentifier: String = BuildIdentity.bundleIdentifier) {
        plistName = bundleIdentifier + ".agent.plist"
    }

    /// The item's status as ServiceManagement reports it.
    @concurrent package func status() async -> AgentRegistrationStatus {
        RegistrationStatusMapping.status(SMAppService.agent(plistName: plistName).status)
    }

    /// Registers the item; launchd starts the agent at once (`RunAtLoad`).
    @concurrent package func register() async throws(AgentRegistrationError) {
        do {
            try SMAppService.agent(plistName: plistName).register()
            Log.platform.notice("registered the background item")
        } catch {
            let code = (error as NSError).code
            Log.platform.error("registering the background item failed: code \(code, privacy: .public)")
            throw .failed(code: code)
        }
    }

    /// Unregisters the item; launchd stops the agent (`SIGTERM`).
    @concurrent package func unregister() async throws(AgentRegistrationError) {
        do {
            try await SMAppService.agent(plistName: plistName).unregister()
            Log.platform.notice("unregistered the background item")
        } catch {
            let code = (error as NSError).code
            Log.platform.error("unregistering the background item failed: code \(code, privacy: .public)")
            throw .failed(code: code)
        }
    }

    /// Opens System Settings at Login Items, where the user approves the item.
    @concurrent package func openLoginItemsSettings() async {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// `SMAppService.Status` as the registrar needs it (PN 1.2.3).
package enum RegistrationStatusMapping {
    /// The registrar's status of `status`. A status a later macOS adds reads as `notFound`, which makes the
    /// registrar write its stamp and register: if the item cannot be registered, `register()` fails with the OS's
    /// code and the app shows `notRunning(.registerFailed)`, so an unknown state is never taken for a running agent.
    package static func status(_ status: SMAppService.Status) -> AgentRegistrationStatus {
        switch status {
        case .notRegistered: .notRegistered
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }
}
