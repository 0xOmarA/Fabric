/// The background item that runs the headless role (PN 1.2.3): declared here, implemented by FabricPlatform's
/// `ServiceManagementRegistration` over `SMAppService.agent(plistName:)`, and driven by the app's registrar.
///
/// `status` only chooses between register, re-register and approval; it never proves that delivery works
/// (F-PN3): the registrar verifies a live agent through `agent.sqlite` and the process probe. No automated test
/// registers a real item outside the opt-in platform suite.
///
/// ```swift
/// switch await registration.status() {
/// case .notRegistered, .notFound: try await registration.register()
/// case .requiresApproval: state = .needsApproval
/// case .enabled: verify()
/// }
/// ```
package protocol AgentRegistration: Sendable {
    /// The item's status as ServiceManagement reports it.
    func status() async -> AgentRegistrationStatus
    /// Registers the item; launchd starts the agent at once (`RunAtLoad`).
    func register() async throws(AgentRegistrationError)
    /// Unregisters the item; launchd stops the agent (`SIGTERM`).
    func unregister() async throws(AgentRegistrationError)
    /// Opens System Settings at Login Items, where the user approves the item.
    func openLoginItemsSettings() async
}

/// `SMAppService.Status` as the registrar needs it.
package enum AgentRegistrationStatus: Sendable, Equatable {
    /// Not registered.
    case notRegistered
    /// Registered and allowed to run.
    case enabled
    /// Registered, but the user must allow it in System Settings (switched off under Login Items).
    case requiresApproval
    /// ServiceManagement cannot find the plist in the bundle.
    case notFound
}

/// Why a registration call failed.
package enum AgentRegistrationError: Error, Sendable, Equatable {
    /// ServiceManagement threw; its error code, kept for the log and the banner (`registerFailed(code:)`).
    case failed(code: Int)
}
