internal import FabricCore
package import Foundation

/// A running Synapse of a test's own (FabricTestHarness): Synapse 1.165 from `.tools/synapse/venv`
/// (scripts/install-synapse.sh), in a numbered run folder with its SQLite database, media and log, on a loopback port,
/// with federation off, no statistics or metrics, raised rate limits unless the options ask for Synapse's own, and its
/// users registered through the shared secret.
///
/// A test that only needs Synapse to answer asks the farm for a tenant instead
/// (`ServerFarm.tenant(_:on:test:file:)` with `HomeserverKind.synapse`), as for tuwunel: one Synapse per test process
/// and configuration, fresh users and rooms per test. An instance of its own is for what a shared server cannot give:
/// options a tenant cannot ask for (single sign-on through `OIDCProvider`, presence off, Synapse's own rate limits,
/// closed registration), a server a test stops, or a large account measured alone.
///
/// A start clones a template database (`SynapseTemplateStore`, built once per machine and Synapse build) and returns
/// once Synapse answers `/versions`: about one second of Synapse's own start. `stop` ends it, gives the pool slot back
/// and deletes the folder.
///
/// ```swift
/// try await SynapseInstance.withInstance(SynapseOptions(presence: .disabled)) { synapse in
///     let alice = try await synapse.registerUser(prefix: "alice")
/// }
/// ```
package actor SynapseInstance {
    /// Base URL, `http://127.0.0.1:<port>`.
    package nonisolated let baseURL: URL
    /// The server's own address, `baseURL`, named as a tenant's is.
    package nonisolated var serverURL: URL {
        baseURL
    }
    /// The server name.
    package nonisolated let serverName: String
    /// The options it runs with.
    package nonisolated let options: SynapseOptions
    /// The run folder holding the configuration, database, media and log.
    package nonisolated let directory: URL
    /// The server process, under its lifeline.
    package nonisolated let process: ManagedProcess
    /// Its PostgreSQL server under `SynapseStorage.postgres`, stopped after it.
    private let postgres: SynapsePostgres?
    /// The token `/register` takes, when the options require one (`SynapseRegistration.tokenRequired`); `nil` when
    /// registration is closed.
    package nonisolated let registrationToken: String?

    /// The shared secret users are registered with.
    nonisolated let sharedSecret: String
    /// Raw requests.
    private let http: HarnessHTTP
    /// The admin the template registered first.
    nonisolated let operatorAccount: TestAccount
    /// The pool slot `stop` gives back.
    private let slot: PoolSlot
    /// Whether `stop` already ran.
    private var stopped = false

    /// Wraps a started server.
    private init(started: SynapseLauncher.Started, directory: URL, slot: PoolSlot) {
        /// What the server was started with.
        let configuration = started.running.configuration
        baseURL = configuration.baseURL
        serverName = configuration.options.serverName
        options = configuration.options
        self.directory = directory
        process = started.running.process
        postgres = started.running.postgres
        registrationToken = started.registrationToken
        sharedSecret = configuration.sharedSecret
        http = HarnessHTTP(baseURL: configuration.baseURL)
        operatorAccount = started.operatorAccount
        self.slot = slot
    }

    /// Starts an instance with `options`; waits until it answers `/versions`. Takes a slot of the shared pool, waiting
    /// while all are held, unless the caller passes one it holds.
    package static func start(_ options: SynapseOptions = SynapseOptions(), using slot: PoolSlot? = nil) async throws(HarnessFailure) -> SynapseInstance {
        let pool = HarnessPool.shared
        let slot = if let slot { slot } else { await pool.acquire() }
        do throws(HarnessFailure) {
            let directory = try await pool.allocateDirectory(suite: "synapse")
            let started = try await SynapseLauncher(environment: .current).startFromTemplate(options: options, directory: directory)
            return SynapseInstance(started: started, directory: directory, slot: slot)
        } catch {
            await slot.release()
            throw error
        }
    }

    /// Runs `body` against a fresh instance and stops it afterwards, whatever `body` does; the run folder is kept when
    /// `body` threw. `slot` is a slot the caller already holds (see `start(_:using:)`).
    package static func withInstance<Result, Failure: Error>(
        _ options: SynapseOptions = SynapseOptions(), using slot: PoolSlot? = nil, body: (SynapseInstance) async throws(Failure) -> Result
    ) async throws(InstanceRunFailure<Failure>) -> Result {
        let instance: SynapseInstance
        do {
            instance = try await start(options, using: slot)
        } catch {
            throw .start(error)
        }
        let result: Result
        do {
            result = try await body(instance)
        } catch {
            await instance.stop(retaining: .keep)
            throw .body(error)
        }
        await instance.stop()
        return result
    }

    /// Registers a user through the shared secret; its localpart is `<prefix>-<8 hex digits>`.
    /// A registration whose request never got an answer is begun again under a new name (`SetupRetry`); one under a
    /// name the test chose (`registerUser(localpart:)`) is not, since a lost first try may have taken that name.
    package func registerUser(prefix: String) async throws(HarnessFailure) -> TestAccount {
        try await SetupRetry.standard.run("POST /_synapse/admin/v1/register") { _ throws(HarnessFailure) in
            try await registerUser(localpart: "\(prefix.lowercased())-\(UUID().uuidString.lowercased().prefix(8))")
        }
    }

    /// Registers the user `localpart` (an ordinary user) through the shared secret.
    package func registerUser(localpart: String) async throws(HarnessFailure) -> TestAccount {
        try await SharedSecretRegistration(http: http, sharedSecret: sharedSecret)
            .register(localpart: localpart, password: "pw-\(UUID().uuidString.lowercased())")
    }

    /// The server's admin: the operator the template registered first.
    package func admin() -> TestAccount {
        operatorAccount
    }

    /// A raw request as `account`, or unauthenticated when `account` is `nil`.
    package func request(_ request: RawAdminRequest, as account: TestAccount?) async throws(HarnessFailure) -> RawJSONResponse {
        try await SetupRetry.standard.send(request, bearer: account?.accessToken, through: http)
    }

    /// A raw request as the admin, for Synapse's admin API (`/_synapse/admin/...`).
    package func adminRequest(_ request: RawAdminRequest) async throws(HarnessFailure) -> RawJSONResponse {
        try await SetupRetry.standard.send(request, bearer: operatorAccount.accessToken, through: http)
    }

    /// Where an OpenID Connect provider sends the browser back to Synapse: the redirect URI a stand-in provider must
    /// accept for the client of `OIDCProvider.clientID`.
    package nonisolated var oidcCallbackURL: URL {
        baseURL.appending(path: "_synapse/client/oidc/callback")
    }

    /// Last lines of the server log, attached to failing tests.
    package nonisolated func logTail(lines: Int) -> String {
        process.logTail(lines: lines)
    }

    /// The folder holding `homeserver.db` and the signing key.
    package nonisolated var databaseDirectory: URL {
        directory.appending(path: "db", directoryHint: .isDirectory)
    }

    /// Ends the server and returns once it is gone, puts the slot back into the pool and deletes the folder unless
    /// `retaining` keeps it or `FABRIC_KEEP_RUN_DIRS=1` asks to.
    package func stop(retaining: DirectoryRetention = .discard) async {
        guard !stopped else {
            return
        }
        stopped = true
        await SynapseLauncher.terminate(process)
        await postgres?.stop()
        await slot.release()
        switch (retaining, HarnessEnvironment.runDirectoryRetention) {
        case (.discard, .discard):
            try? FileManager.default.removeItem(at: directory)
        case (.keep, _), (_, .keep):
            break
        }
    }

    /// The instance as the server of a tenant (`TestTenant`): what a capability test of a server of its own needs,
    /// such as a seeded large account. Its users register through the shared secret; it needs a registration token.
    nonisolated func farmServer() throws(HarnessFailure) -> FarmServer {
        guard let registrationToken else {
            throw .invalidVariant(reason: "a tenant's Synapse takes registration tokens, as a shared tuwunel does")
        }
        return FarmServer(
            homeserver: .synapse, registrar: .sharedSecret(sharedSecret), configuration: ServerConfiguration(serverName: serverName),
            process: process, serverURL: baseURL, registrationToken: registrationToken, operatorAccount: .registered(operatorAccount), broker: nil)
    }
}
