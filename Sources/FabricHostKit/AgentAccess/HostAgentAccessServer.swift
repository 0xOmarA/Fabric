internal import FabricAccount
internal import FabricAgentAccess
internal import FabricCore
internal import FabricJSON
internal import FabricMCP
internal import FabricNotify
internal import FabricPlatform
internal import FabricRuntime
internal import FabricStore
internal import FabricWork
internal import Foundation
internal import os

/// An agent-access host's server (agent access 17.3, W12.7e's part): `AgentAccess.compose` over the host's parts, as
/// the agent composes it, with `HostAccessListener` on the loopback port in place of the XPC listener, the host's
/// recording presenter for the notices, the test Keychain's grant anchor, and the demand going to the host's
/// `ServingStanding` the way the agent's lifecycle feeds it. It writes `accessListening` with the bound port once it is bound, or
/// `accessFailed` with the reason (a catalog failing 5.8 among them) while the rest of the host keeps running.
enum HostAgentAccessServer {
    /// Composes `catalog` (production's in every host process) and serves until the calling task is cancelled, its
    /// list methods paging at `listPageSize`; a catalog that fails 5.8 returns at once after `accessFailed`, leaving
    /// the rest of the host running.
    static func run(
        port: HostAccessPort, rates: RateLimitMode, catalog: [AccessCatalogEntry], listPageSize: ListPageSize, environment: HostEnvironment,
        access: ProcessAccess, demand: HostDemand, serving: HostAccessServing, output: HostOutput
    ) async {
        guard
            case .composed(let service, let listener, let kinds) = await compose(
                port: port, rates: rates, catalog: catalog, listPageSize: listPageSize, environment: environment, access: access, demand: demand,
                output: output)
        else {
            return
        }
        serving.attach(service, kinds: kinds)
        let bound: UInt16
        do {
            bound = try await listener.start()
        } catch {
            output.event("accessFailed", ["reason": "cannot listen on the access port"])
            return
        }
        output.event("accessListening", ["port": .number(JSONNumber(Int64(bound)))])
        await service.run()
    }

    /// The server `AgentAccess.compose` builds over the host's parts with its listener not started yet, its list methods
    /// paging at `listPageSize` (the size the served catalog's `HostAccessCatalog` names, which every caller states), or
    /// `failed` after `accessFailed` with the reason (a catalog failing 5.8: `catalog: …`, logged as a `fault`).
    static func compose(
        port: HostAccessPort, rates: RateLimitMode, catalog: [AccessCatalogEntry], listPageSize: ListPageSize, environment: HostEnvironment,
        access: ProcessAccess, demand: HostDemand, output: HostOutput
    ) async -> HostAccessComposition {
        let listener: HostAccessListener
        let parts: AgentAccessParts
        do {
            listener = try HostAccessListener(port: port)
            parts = try await Self.parts(
                listener: listener, rates: rates, catalog: catalog, listPageSize: listPageSize, environment: environment, access: access, demand: demand)
        } catch {
            output.event("accessFailed", ["reason": .string(String(describing: error))])
            return .failed
        }
        do {
            return .composed(try AgentAccess.compose(parts), listener, parts.kinds)
        } catch {
            Log.agentAccess.fault("the agent-access catalog failed its checks; the server stays off")
            listener.stop()
            output.event("accessFailed", ["reason": .string("catalog: \(error)")])
            return .failed
        }
    }

    /// The parts the host composes agent access from, over `listener`: the host's stores, signals, clocks and recording
    /// presenter, the test Keychain's grant anchor and the host's demand, the list methods paging at `listPageSize`, which
    /// every caller states. `compose` passes the loopback listener; a test that drives connections in process passes its
    /// own, so it composes exactly what the host serves.
    static func parts(
        listener: any MCPListener, rates: RateLimitMode, catalog: [AccessCatalogEntry], listPageSize: ListPageSize,
        environment: HostEnvironment, access: ProcessAccess, demand: HostDemand
    ) async throws(HostAccessPartsFailure) -> AgentAccessParts {
        let registry: AgentAccessRegistry
        do {
            registry = try await AgentAccessRegistry.open(environment.paths, profile: environment.runtime.role.connectionProfile)
        } catch {
            throw .registry(error)
        }
        let kinds: RegisteredKinds
        do {
            kinds = try AgentAccessKinds.table()
        } catch {
            throw .kinds(error)
        }
        return AgentAccessParts(
            catalog: catalog, listener: listener, accounts: access, accessRegistry: registry, devicePreferences: environment.preferences,
            agentStore: environment.agentStore, grantAnchor: KeychainGrantAnchor(backend: environment.keychain, item: environment.namespace.grantAnchorItem),
            notices: PresenterAgentAccessNotices(presenter: environment.runtime.presenter, renderer: environment.runtime.renderer) { account in
                await AccountPrivacy.level(of: account, in: access)
            }, demand: HostDemandSink(demand: demand), signals: environment.signals, clock: environment.time.source,
            activity: environment.runtime.activity, build: environment.options.build, kinds: kinds, rates: rates, listPageSize: listPageSize)
    }
}

/// Why the host's agent-access parts could not be had.
enum HostAccessPartsFailure: Error, Sendable {
    /// The registry's `agent_access` module could not be opened.
    case registry(StoreFailure)
    /// Agent access's command kinds failed their registration.
    case kinds(KindRegistrationError)
}

/// What composing the host's server gave.
enum HostAccessComposition {
    /// The service and its listener, not started, with the command kinds it was composed with.
    case composed(AgentAccessService, HostAccessListener, RegisteredKinds)
    /// Nothing serves; `accessFailed` was written.
    case failed
}

/// The demanded accounts go to the host's standing (agent access 2.4), as the agent's lifecycle hands them to
/// `ServingStanding`.
struct HostDemandSink: AccessDemandSink {
    /// The host's demand.
    let demand: HostDemand

    /// Replaces the demanded set.
    func publish(_ demanded: Set<AccountKey>) async {
        demand.set(demanded)
    }
}
