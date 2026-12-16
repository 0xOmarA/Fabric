package import Foundation

/// The shared servers of a test process: one per homeserver kind and `ServerConfiguration`, started on first use and
/// running until the process exits (ES 1.13.1). tuwunel is the default; a test that runs against Synapse as well asks
/// for `HomeserverKind.synapse`, whose servers take the options `SynapseOptions(sharing:)` makes of the configuration.
///
/// A test that only needs tuwunel to answer asks for a tenant (`tenant(_:test:file:)`): a namespace of its own on the
/// configuration's server, whose users, names and rooms no other test touches (`TestTenant`). The first caller of a
/// configuration starts its server and every caller that arrives meanwhile waits for that one start (single flight);
/// later callers get the running server at once, so what a test pays for its server is the users it registers. The
/// start runs in a task of the farm, not of the caller, so a cancelled first caller does not fail the others; a
/// start that fails is forgotten, and the next caller starts the configuration again.
///
/// Servers are never stopped: each runs under its stdin lifeline (`ManagedProcess`), which ends it when the test
/// process exits, so the farm needs no slot of `HarnessPool` and no teardown. Configurations no tenant may share
/// (`ServerConfiguration.sharing`) are refused with `HarnessFailure.unshareable`.
///
/// ```swift
/// let tenant = try await ServerFarm.shared.tenant(ServerConfiguration(guests: .allowed))
/// let alice = try await tenant.registerUser(prefix: "alice")
/// let alias = tenant.name("lobby")
/// ```
package actor ServerFarm {
    /// The farm of this process.
    package static let shared = ServerFarm(environment: .current)

    /// Where tuwunel and the run folder are.
    private let environment: HarnessEnvironment
    /// The start, running or finished, of each configuration's server.
    private var servers: [FarmKey: Task<Result<FarmServer, HarnessFailure>, Never>] = [:]
    /// How many times a server of each configuration was launched, for the farm's self-tests.
    private var launchCounts: [FarmKey: Int] = [:]
    /// How many tenants the farm handed out, the ordinal of the next tenant's tag.
    private var tenantCount = 0

    /// A farm whose servers run in `environment`.
    private init(environment: HarnessEnvironment) {
        self.environment = environment
    }

    /// A new tenant on the server of `configuration`, started now when it is not running yet.
    ///
    /// `test` and `file` name the calling test in the tenant's tag (`TenantNaming`), so a user or room seen in a shared
    /// server's log leads back to the test that made it; the defaults are the caller's own function and file.
    package func tenant(
        _ configuration: ServerConfiguration = .standard, on homeserver: HomeserverKind = .tuwunel, test: String = #function,
        file: String = #fileID
    ) async throws(HarnessFailure) -> TestTenant {
        switch configuration.sharing {
        case .shared: break
        case .exclusive(let reason): throw .unshareable(reason)
        }
        tenantCount &+= 1
        let naming = TenantNaming(test: "\(file)/\(test)", ordinal: tenantCount)
        let server = try await server(for: FarmKey(homeserver: homeserver, configuration: configuration))
        return TestTenant(server: server, naming: naming)
    }

    /// How many times this farm launched a server of `configuration`: one once it runs, whatever the number of
    /// tenants.
    package func launches(of configuration: ServerConfiguration, on homeserver: HomeserverKind = .tuwunel) -> Int {
        launchCounts[FarmKey(homeserver: homeserver, configuration: configuration), default: 0]
    }

    /// The running server of `configuration`, after the one start every concurrent caller shares.
    private func server(for key: FarmKey) async throws(HarnessFailure) -> FarmServer {
        let start: Task<Result<FarmServer, HarnessFailure>, Never>
        if let existing = servers[key] {
            start = existing
        } else {
            launchCounts[key, default: 0] &+= 1
            let environment = environment
            start = Task { () async -> Result<FarmServer, HarnessFailure> in
                do throws(HarnessFailure) {
                    switch key.homeserver {
                    case .tuwunel: return .success(try await FarmServer.start(key.configuration, environment: environment))
                    case .synapse: return .success(try await FarmServer.startSynapse(key.configuration, environment: environment))
                    }
                } catch {
                    return .failure(error)
                }
            }
            servers[key] = start
        }
        let outcome = await start.value
        if case .failure = outcome, servers[key] == start {
            servers[key] = nil
        }
        return try outcome.get()
    }
}

/// What the farm keeps one server of.
private struct FarmKey: Hashable, Sendable {
    /// The implementation.
    let homeserver: HomeserverKind
    /// The configuration.
    let configuration: ServerConfiguration
}

/// How a farm server's tenants register their users.
enum FarmRegistrar: Sendable {
    /// Two-step UIA with the server's registration token (tuwunel).
    case registrationToken
    /// Synapse's shared-secret registration with this secret.
    case sharedSecret(String)
}

/// One running server and what its tenants need of it.
struct FarmServer: Sendable {
    /// The implementation.
    let homeserver: HomeserverKind
    /// How tenants register users.
    let registrar: FarmRegistrar
    /// The configuration it runs.
    let configuration: ServerConfiguration
    /// The server process, under its lifeline.
    let process: ManagedProcess
    /// The server's own address.
    let serverURL: URL
    /// The token users register with.
    let registrationToken: String
    /// The operator account its template registered first: the admin, a member of the admin room where it exists;
    /// `unknown` for a server started from a database seeded elsewhere.
    let operatorAccount: OperatorPresence
    /// The client registration and callback relay of a legacy SSO configuration, kept running with the server.
    let broker: SSOBroker?

    /// Starts a server of `configuration` from its template in a numbered `farm` folder of the run.
    static func start(_ configuration: ServerConfiguration, environment: HarnessEnvironment) async throws(HarnessFailure) -> FarmServer {
        let variant = InstanceVariant(suite: "farm", configuration: configuration)
        let directory = try await HarnessPool.shared.allocateDirectory(suite: variant.suite)
        return try await launch(variant, in: directory, environment: environment, phases: .unobserved)
    }

    /// Start the server in its allocated folder. If the launch fails or is cancelled, close the process and
    /// the optional SSO broker before returning control to the owner of the folder and any pool slot.
    static func launch(
        _ variant: InstanceVariant, in directory: URL, environment: HarnessEnvironment, phases: StartPhaseObserver
    ) async throws(HarnessFailure) -> FarmServer {
        let configuration = variant.configuration
        let database: URL
        let operatorAccount: OperatorPresence
        switch configuration.database {
        case .prebuilt(let folder):
            database = folder
            operatorAccount = .unknown
        case .freshTemplate:
            let template = try await TemplateStore.shared.template(for: configuration, environment: environment)
            database = template.database
            operatorAccount = .registered(template.operatorAccount)
        }
        try TemplateBuilder.clone(database, to: directory.appending(path: "db", directoryHint: .isDirectory))
        try await phases.report(.cloned, starting: variant.suite)
        let token = UUID().uuidString.lowercased()
        let broker: SSOBroker? =
            switch configuration.sso {
            case .none: nil
            case .upstream(let issuer): try await SSOBroker.prepare(issuer: issuer)
            case .standIn: nil
            }
        do throws(HarnessFailure) {
            let running = try await TuwunelLauncher(environment: environment).start(
                configuration: configuration, directory: directory, registrationToken: token, identityProvider: broker?.settings,
                phases: phases)
            do throws(HarnessFailure) {
                try await phases.report(.answered(running.process), starting: variant.suite)
                try await broker?.connect(to: running.baseURL)
            } catch {
                await TuwunelLauncher.terminate(running.process)
                throw error
            }
            return FarmServer(
                homeserver: .tuwunel, registrar: .registrationToken, configuration: configuration, process: running.process,
                serverURL: running.baseURL, registrationToken: token, operatorAccount: operatorAccount, broker: broker)
        } catch {
            await broker?.stop()
            throw error
        }
    }

    /// Starts a Synapse with the options of `configuration` (`SynapseOptions(sharing:)`) in a numbered `farm-synapse`
    /// folder of the run, from its template.
    static func startSynapse(_ configuration: ServerConfiguration, environment: HarnessEnvironment) async throws(HarnessFailure) -> FarmServer {
        let options = try SynapseOptions(sharing: configuration)
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "farm-synapse")
        let started = try await SynapseLauncher(environment: environment).startFromTemplate(options: options, directory: directory)
        guard let token = started.registrationToken else {
            await SynapseLauncher.terminate(started.running.process)
            throw .invalidVariant(reason: "a shared Synapse takes registration tokens, as a shared tuwunel does")
        }
        return FarmServer(
            homeserver: .synapse, registrar: .sharedSecret(started.running.configuration.sharedSecret), configuration: configuration,
            process: started.running.process, serverURL: started.running.configuration.baseURL, registrationToken: token,
            operatorAccount: .registered(started.operatorAccount), broker: nil)
    }
}
