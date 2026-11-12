package import Foundation

/// The shared tuwunel servers of a test process: one per `ServerConfiguration`, started on first use and running
/// until the process exits (ES 1.13.1).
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
    private var servers: [ServerConfiguration: Task<Result<FarmServer, HarnessFailure>, Never>] = [:]
    /// How many times a server of each configuration was launched, for the farm's self-tests.
    private var launchCounts: [ServerConfiguration: Int] = [:]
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
        _ configuration: ServerConfiguration = .standard, test: String = #function, file: String = #fileID
    ) async throws(HarnessFailure) -> TestTenant {
        switch configuration.sharing {
        case .shared: break
        case .exclusive(let reason): throw .unshareable(reason)
        }
        tenantCount &+= 1
        let naming = TenantNaming(test: "\(file)/\(test)", ordinal: tenantCount)
        let server = try await server(for: configuration)
        return TestTenant(server: server, naming: naming)
    }

    /// How many times this farm launched a server of `configuration`: one once it runs, whatever the number of
    /// tenants.
    package func launches(of configuration: ServerConfiguration) -> Int {
        launchCounts[configuration, default: 0]
    }

    /// The running server of `configuration`, after the one start every concurrent caller shares.
    private func server(for configuration: ServerConfiguration) async throws(HarnessFailure) -> FarmServer {
        let start: Task<Result<FarmServer, HarnessFailure>, Never>
        if let existing = servers[configuration] {
            start = existing
        } else {
            launchCounts[configuration, default: 0] &+= 1
            let environment = environment
            start = Task { () async -> Result<FarmServer, HarnessFailure> in
                do throws(HarnessFailure) {
                    return .success(try await FarmServer.start(configuration, environment: environment))
                } catch {
                    return .failure(error)
                }
            }
            servers[configuration] = start
        }
        let outcome = await start.value
        if case .failure = outcome, servers[configuration] == start {
            servers[configuration] = nil
        }
        return try outcome.get()
    }
}

/// One running shared server and what its tenants need of it.
struct FarmServer: Sendable {
    /// The configuration it runs.
    let configuration: ServerConfiguration
    /// The server process, under its lifeline.
    let process: ManagedProcess
    /// The server's own address.
    let serverURL: URL
    /// The token users register with.
    let registrationToken: String
    /// The operator account its template registered first: the admin, a member of the admin room where it exists.
    let operatorAccount: TestAccount
    /// The client registration and callback relay of a legacy SSO configuration, kept running with the server.
    let broker: SSOBroker?

    /// Starts a server of `configuration` from its template in a numbered `farm` folder of the run.
    static func start(_ configuration: ServerConfiguration, environment: HarnessEnvironment) async throws(HarnessFailure) -> FarmServer {
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "farm")
        let template = try await TemplateStore.shared.template(for: configuration, environment: environment)
        try TemplateBuilder.clone(template.database, to: directory.appending(path: "db", directoryHint: .isDirectory))
        let token = UUID().uuidString.lowercased()
        let broker: SSOBroker? =
            switch configuration.sso {
            case .none: nil
            case .upstream(let issuer): try await SSOBroker.prepare(issuer: issuer)
            case .standIn: nil
            }
        do throws(HarnessFailure) {
            let running = try await TuwunelLauncher(environment: environment).start(
                configuration: configuration, directory: directory, registrationToken: token, identityProvider: broker?.settings)
            do throws(HarnessFailure) {
                try await broker?.connect(to: running.baseURL)
            } catch {
                await TuwunelLauncher.terminate(running.process)
                throw error
            }
            return FarmServer(
                configuration: configuration, process: running.process, serverURL: running.baseURL, registrationToken: token,
                operatorAccount: template.operatorAccount, broker: broker)
        } catch {
            await broker?.stop()
            throw error
        }
    }
}
