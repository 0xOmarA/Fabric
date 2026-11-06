internal import FabricAccount
internal import FabricAgentAccess
internal import FabricCore
internal import FabricNotify
internal import FabricPlatform
internal import FabricRuntime
internal import FabricStore
internal import FabricStrings
internal import FabricWork
internal import Foundation
internal import os

/// The agent's agent-access server (agent access 2.1, 2.6): the parts of `AgentAccessParts` as the headless role has
/// them, composed once at start and run as a process-long child task of `AgentMain.run`, a sibling of the lifecycle.
///
/// | Part | Value |
/// |---|---|
/// | Catalog | the production catalog |
/// | Listener | `XPCAccessListener` on `<bundle id>.mcp`, admitting the bundled helper's code only |
/// | Accounts | the runtimes' `ProcessAccess`, which follows the newest episode |
/// | Grants | the registry's `agent_access` module and the Keychain anchor in the channel's namespace |
/// | Notices | the presenter, each account's privacy level read from its store |
/// | Demand | the lifecycle's event feed (`demandChanged`), which `ServingStanding` reads |
///
/// A catalog that fails its invariants (5.8), or a registry module that cannot be opened, leaves the server off with a
/// `fault` log; the agent keeps delivering notifications.
enum AgentAccessComposition {
    /// The composed service, or `nil` when it could not be composed (logged).
    static func service(
        process: AgentProcess, runtimes: AgentRuntimes, events: AgentEventFeed, options: AgentLaunchOptions
    ) async -> AgentAccessService? {
        let registry: AgentAccessRegistry
        let kinds: RegisteredKinds
        do {
            registry = try await AgentAccessRegistry.open(process.paths, profile: .agent)
            kinds = try AgentAccessKinds.table()
        } catch {
            Log.agentAccess.fault("agent access could not be composed: \(String(describing: error), privacy: .public)")
            return nil
        }
        let accounts = runtimes.accounts
        let service = XPCAccessListener.serviceName(bundleIdentifier: Bundle.main.bundleIdentifier ?? "app.fabric")
        let listener = XPCAccessListener(service: service, requirement: XPCAccessListener.helperRequirement(service: service))
        let notices = PresenterAgentAccessNotices(presenter: process.presenter, renderer: NotificationTextRenderer(resolver: .main)) { account in
            await AccountPrivacy.level(of: account, in: accounts)
        }
        let parts = AgentAccessParts(
            catalog: AccessCatalog.productionEntries, listener: listener, accounts: accounts, accessRegistry: registry,
            devicePreferences: process.preferences, agentStore: process.agentStore,
            grantAnchor: KeychainGrantAnchor(backend: SystemKeychain(), item: options.namespace.grantAnchorItem), notices: notices,
            demand: LifecycleDemandSink(events: events), signals: process.signals, clock: options.time, activity: ProcessActivityAssertions(),
            build: process.builds.running, kinds: kinds, rates: .standard)
        do {
            let composed = try AgentAccess.compose(parts)
            listener.start()
            return composed
        } catch {
            Log.agentAccess.fault("the agent-access catalog failed its checks; the server stays off: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}

/// The demanded accounts go to the lifecycle's event feed (agent access 2.4), which hands them to `ServingStanding`.
struct LifecycleDemandSink: AccessDemandSink {
    /// The lifecycle's events.
    let events: AgentEventFeed

    /// Sends the demanded set.
    func publish(_ demanded: Set<AccountKey>) async {
        events.send(.demandChanged(demanded))
    }
}
