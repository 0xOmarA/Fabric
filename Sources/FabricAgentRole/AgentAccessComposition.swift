internal import FabricAccount
internal import FabricAgentAccess
internal import FabricCore
internal import FabricMCP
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
    /// The composed service, or `nil` when it could not be composed (logged). Only the parts that reach the system are
    /// chosen here: the XPC listener, the login Keychain and the listener's start.
    static func service(process: AgentProcess, runtimes: AgentRuntimes, events: AgentEventFeed) async -> AgentAccessService? {
        let service = XPCAccessListener.serviceName(bundleIdentifier: Bundle.main.bundleIdentifier ?? "app.fabric")
        let listener = XPCAccessListener(service: service, requirement: XPCAccessListener.helperRequirement(service: service))
        let parts: AgentAccessParts
        do {
            parts = try await Self.parts(
                of: process.episodeParts, preferences: process.preferences, accounts: runtimes.accounts, events: events, listener: listener,
                keychain: SystemKeychain(), presenter: process.presenter)
        } catch {
            Log.agentAccess.fault("agent access could not be composed: \(String(describing: error), privacy: .public)")
            return nil
        }
        do {
            let composed = try AgentAccess.compose(parts)
            listener.start()
            return composed
        } catch {
            Log.agentAccess.fault("the agent-access catalog failed its checks; the server stays off: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// The agent's choice of agent access's parts (2.6) over `listener`, `keychain` and `presenter`: the production
    /// catalog, the standard rate limits, the registry's `agent_access` module, the grant anchor at the launch's
    /// namespace's anchor item, the lifecycle's event feed as the demand sink, the process's stores and signals, the
    /// role's clocks and the running build. Everything here but the three given parts is the agent's own, so a test
    /// checks the choices without an XPC listener or the login Keychain.
    static func parts(
        of process: AgentEpisodeParts, preferences: DevicePreferences, accounts: ProcessAccess, events: AgentEventFeed, listener: any MCPListener,
        keychain: any KeychainBackend, presenter: any NotificationPresenter
    ) async throws(AgentAccessPartsFailure) -> AgentAccessParts {
        let registry: AgentAccessRegistry
        do {
            registry = try await AgentAccessRegistry.open(process.paths, profile: .agent)
        } catch {
            throw .registry(error)
        }
        let kinds: RegisteredKinds
        do {
            kinds = try AgentAccessKinds.table()
        } catch {
            throw .kinds(error)
        }
        let notices = PresenterAgentAccessNotices(presenter: presenter, renderer: NotificationTextRenderer(resolver: .main)) { account in
            await AccountPrivacy.level(of: account, in: accounts)
        }
        return AgentAccessParts(
            catalog: AccessCatalog.productionEntries, listener: listener, accounts: accounts, accessRegistry: registry, devicePreferences: preferences,
            agentStore: process.agentStore, grantAnchor: KeychainGrantAnchor(backend: keychain, item: process.options.namespace.grantAnchorItem),
            notices: notices, demand: LifecycleDemandSink(events: events), signals: process.signals, clock: process.options.time,
            activity: ProcessActivityAssertions(), build: process.build, kinds: kinds, rates: .standard, listPageSize: .standard)
    }
}

/// Why the agent's agent-access parts could not be had.
enum AgentAccessPartsFailure: Error, Sendable {
    /// The registry's `agent_access` module could not be opened.
    case registry(StoreFailure)
    /// Agent access's command kinds failed their registration.
    case kinds(KindRegistrationError)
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
