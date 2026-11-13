internal import FabricJSON
internal import Foundation

/// Starts Synapse processes: writes the configuration, runs `synapse.app.homeserver` under its lifeline and waits until
/// it answers.
///
/// Synapse cannot be told to take an ephemeral port and report it (it logs the port it was configured with), so the
/// launcher reserves a free loopback port first (`PortReservation`) and tries another when the bind fails. Readiness is
/// two steps, as for tuwunel: the log line `Synapse now listening on TCP port <port>`, which Synapse writes once its
/// listener is up, awaited as Synapse appends it to its log, then exactly one `GET /_matrix/client/versions`, which
/// must answer 200. No deadline, no retry, no poll.
///
/// The database comes from a template (`SynapseTemplateStore`), because creating Synapse's schema on an empty SQLite
/// database takes about three seconds of the four a first start takes, and a start on a database that exists under a
/// second.
struct SynapseLauncher: Sendable {
    /// Where Synapse's Python environment is.
    let environment: HarnessEnvironment

    /// The most attempts for a reserved port that another process took between reservation and bind.
    private static let reservedPortAttempts = 3
    /// The text Synapse logs once its listener is up.
    private static let listeningMarker = "Synapse now listening on TCP port "
    /// What Synapse's log says when its port is taken.
    private static let bindFailureMarkers = ["Address already in use", "CannotListenError"]

    /// A server that answers.
    struct Running: Sendable {
        /// The server process, under its lifeline.
        let process: ManagedProcess
        /// The configuration it runs with.
        let configuration: SynapseConfiguration
        /// Its PostgreSQL server under `SynapseStorage.postgres`, stopped after it.
        var postgres: SynapsePostgres? = nil
    }

    /// A running server started from the template of its options, with what a test needs of it.
    struct Started: Sendable {
        /// The server.
        let running: Running
        /// The admin the template registered.
        let operatorAccount: TestAccount
        /// The registration token `/register` takes, when the options require one.
        let registrationToken: String?
    }

    /// Starts Synapse with `options` in `directory`: clones the options' database (the template of the server name, or
    /// a prebuilt one) into `directory/db`, starts the server with a shared secret of its own and, when the options
    /// require a registration token, creates one as the admin.
    func startFromTemplate(options: SynapseOptions, directory: URL) async throws(HarnessFailure) -> Started {
        let template: Template =
            switch options.database {
            case .template: try await SynapseTemplateStore.template(serverName: options.serverName, environment: environment)
            case .prebuilt(let folder): try TemplateManifest.read(from: folder)
            }
        try TemplateBuilder.clone(template.database, to: directory.appending(path: "db", directoryHint: .isDirectory))
        let postgres: SynapsePostgres?
        switch options.storage {
        case .sqlite: postgres = nil
        case .postgres:
            postgres = try await SynapsePostgres.start(from: template.database, serverName: options.serverName, in: directory, environment: environment)
        }
        var running: Running
        do throws(HarnessFailure) {
            running = try await start(options: options, directory: directory, sharedSecret: Self.secret(), postgres: postgres?.port)
        } catch {
            await postgres?.stop()
            throw error
        }
        running.postgres = postgres
        do throws(HarnessFailure) {
            let token: String?
            switch options.registration {
            case .disabled:
                token = nil
            case .tokenRequired:
                token = try await Self.createRegistrationToken(at: running.configuration.baseURL, as: template.operatorAccount)
            }
            return Started(running: running, operatorAccount: template.operatorAccount, registrationToken: token)
        } catch {
            await Self.terminate(running.process)
            await running.postgres?.stop()
            throw error
        }
    }

    /// Starts Synapse with `options` in `directory`, whose `db/` already holds the database and the signing key.
    func start(options: SynapseOptions, directory: URL, sharedSecret: String, postgres: UInt16? = nil) async throws(HarnessFailure) -> Running {
        guard FileManager.default.isExecutableFile(atPath: environment.synapsePython.path(percentEncoded: false)) else {
            throw .toolMissing(name: "Synapse (scripts/install-synapse.sh)", path: environment.synapsePython.path(percentEncoded: false))
        }
        var lastFailure = HarnessFailure.portUnavailable(reason: "no attempt was made")
        for _ in 0..<Self.reservedPortAttempts {
            let port = try await PortReservation.reserve()
            do {
                return try await attempt(options: options, directory: directory, port: port, sharedSecret: sharedSecret, postgres: postgres)
            } catch let failure {
                guard case .processExited(_, _, let tail) = failure, Self.bindFailureMarkers.contains(where: tail.contains) else {
                    throw failure
                }
                lastFailure = failure
            }
        }
        throw lastFailure
    }

    /// Writes the configuration, launches and waits for readiness.
    private func attempt(
        options: SynapseOptions, directory: URL, port: UInt16, sharedSecret: String, postgres: UInt16?
    ) async throws(HarnessFailure) -> Running {
        guard let baseURL = URL(string: "http://127.0.0.1:\(port)") else {
            throw .portUnavailable(reason: "port \(port) does not form a URL")
        }
        let configuration = SynapseConfiguration(
            options: options, directory: directory, port: port, baseURL: baseURL, sharedSecret: sharedSecret, postgresPort: postgres)
        let files = [
            (configuration.file, configuration.rendered()), (configuration.logConfigurationFile, SynapseConfiguration.loggingText),
        ]
        for (location, text) in files {
            do {
                try FileManager.default.createDirectory(at: directory.appending(path: "media"), withIntermediateDirectories: true)
                try text.write(to: location, atomically: true, encoding: .utf8)
            } catch {
                /* FileManager and String.write throw Cocoa errors; their text is the reason. */
                throw .fileSystem(operation: "write Synapse configuration", path: location.path(), reason: "\(error)")
            }
        }
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "synapse", executable: environment.synapsePython,
                arguments: ["-I", "-m", "synapse.app.homeserver", "-c", configuration.file.path(percentEncoded: false)],
                logFile: directory.appending(path: "synapse.log", directoryHint: .notDirectory), input: .lifeline,
                output: .watchedLog))
        do {
            try await waitUntilReady(process: process, baseURL: baseURL)
            return Running(process: process, configuration: configuration)
        } catch {
            await Self.terminate(process)
            throw error
        }
    }

    /// Waits for the listening line, then sends one `/versions` request.
    private func waitUntilReady(process: ManagedProcess, baseURL: URL) async throws(HarnessFailure) {
        let marker = Self.listeningMarker
        let readiness = await PendingWaits.shared.awaiting("synapse to log its listening port") {
            await process.output.firstLine(where: { $0.contains(marker) })
        }
        switch readiness {
        case .found:
            break
        case .ended:
            let exit = await process.exited()
            throw .processExited(name: process.name, exit: exit, logTail: process.logTail(lines: 40))
        case .cancelled:
            throw .cancelled(what: "synapse to log its listening port")
        }
        let path = "/_matrix/client/versions"
        let response: RawJSONResponse
        do {
            response = try await HarnessHTTP(baseURL: baseURL).send(RawAdminRequest(method: .get, path: path))
        } catch {
            throw .notReady(name: process.name, reason: "\(path) after the listening line: \(error)", logTail: process.logTail(lines: 40))
        }
        guard response.status == 200 else {
            throw .notReady(
                name: process.name, reason: "\(path) answered \(response.status) after the listening line", logTail: process.logTail(lines: 40))
        }
    }

    /// Stops a server and returns once it is gone: closes its lifeline, whose wrapper sends `SIGTERM` and, after the
    /// grace, `SIGKILL`. The wait ignores the cancellation of the calling task.
    static func terminate(_ process: ManagedProcess) async {
        process.closeInput()
        _ = await process.exited()
    }

    /// A fresh secret: 32 hex digits.
    static func secret() -> String {
        UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    }

    /// Creates a registration token with unlimited uses as `admin` and returns it.
    private static func createRegistrationToken(at baseURL: URL, as admin: TestAccount) async throws(HarnessFailure) -> String {
        let token = secret()
        let path = "/_synapse/admin/v1/registration_tokens/new"
        _ = try await HarnessHTTP(baseURL: baseURL).send(
            RawAdminRequest(method: .post, path: path, body: ["token": .string(token)]), bearer: admin.accessToken
        ).requiring(status: 200..<300, path: path)
        return token
    }
}

/// The template databases of Synapse: one per server name and Synapse build on this machine, in the machine's cache
/// (`HarnessEnvironment.cacheDirectory`, `synapse-templates/`), built by the first start that needs one and cloned by
/// every start (`TemplateBuilder.clone`).
///
/// A template is a `db/` folder holding `homeserver.db` and the server's signing key, and `operator.json` naming its
/// first user, an admin registered through the shared secret (`TemplateManifest`), so no test's user is ever a
/// server's first user. Builds are single-flight within the process (`TemplateStore.template(key:build:)`) and locked
/// across processes (`RunFolderLock`); a build that died before writing the manifest is discarded and redone.
enum SynapseTemplateStore {
    /// The template of `serverName` for the Synapse of `environment`, built now when there is none.
    static func template(serverName: String, environment: HarnessEnvironment) async throws(HarnessFailure) -> Template {
        let folder = try folder(serverName: serverName, environment: environment)
        let templates = try HarnessPool.createDirectory(folder.deletingLastPathComponent())
        let ready = try await TemplateStore.shared.template(key: folder.path(percentEncoded: false)) { () async throws(HarnessFailure) -> URL in
            let lock = try await RunFolderLock.acquire(templates.appending(path: "\(folder.lastPathComponent).lock"))
            defer { lock.release() }
            if TemplateManifest.exists(in: folder) {
                return folder
            }
            try discard(folder)
            try await build(serverName: serverName, into: folder, environment: environment)
            return folder
        }
        return try TemplateManifest.read(from: ready)
    }

    /// The template folder: the server name and a digest of the Synapse build (its interpreter and the package files
    /// an upgrade replaces) and of this recipe.
    static func folder(serverName: String, environment: HarnessEnvironment) throws(HarnessFailure) -> URL {
        let python = environment.synapsePython
        var parts = ["synapse-template-1", serverName, try MachineCache.identity(of: python, name: "Synapse's Python")]
        let lib = python.deletingLastPathComponent().deletingLastPathComponent().appending(path: "lib", directoryHint: .isDirectory)
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: lib.path(percentEncoded: false))) ?? []
        for version in versions.sorted() where version.hasPrefix("python") {
            let package = lib.appending(path: "\(version)/site-packages/synapse", directoryHint: .isDirectory)
            parts.append(try MachineCache.identity(of: package.appending(path: "__init__.py"), name: "Synapse"))
        }
        let name = serverName.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? String($0) : "_" }.joined()
        return environment.cacheDirectory.appending(
            path: "synapse-templates/\(name)-\(MachineCache.digest(of: parts))", directoryHint: .isDirectory)
    }

    /// The operator's localpart in every template.
    private static let operatorLocalpart = "operator"
    /// The operator's password in every template.
    private static let operatorPassword = "fabric-test-operator"

    /// Builds a template into `folder`: writes a signing key, starts Synapse on the empty database (which creates the
    /// schema), registers the operator as admin, stops it and writes the manifest last.
    private static func build(serverName: String, into folder: URL, environment: HarnessEnvironment) async throws(HarnessFailure) {
        let database = folder.appending(path: "db", directoryHint: .isDirectory)
        let key = database.appending(path: "signing.key", directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(at: database, withIntermediateDirectories: true)
            try "ed25519 a_\(SynapseLauncher.secret().prefix(4)) \(signingSeed())\n".write(to: key, atomically: true, encoding: .utf8)
        } catch {
            /* FileManager and String.write throw Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "create Synapse template", path: folder.path(), reason: "\(error)")
        }
        let secret = SynapseLauncher.secret()
        let launcher = SynapseLauncher(environment: environment)
        let server = try await launcher.start(
            options: SynapseOptions(serverName: serverName, registration: .disabled), directory: folder, sharedSecret: secret)
        let registered: Result<TestAccount, HarnessFailure>
        do throws(HarnessFailure) {
            registered = .success(
                try await SharedSecretRegistration(http: HarnessHTTP(baseURL: server.configuration.baseURL), sharedSecret: secret)
                    .register(localpart: operatorLocalpart, password: operatorPassword, role: .admin))
        } catch {
            registered = .failure(error)
        }
        await SynapseLauncher.terminate(server.process)
        try TemplateManifest.write(try registered.get(), into: folder)
    }

    /// An ed25519 seed for the signing key: 32 random bytes in unpadded base64, as Synapse writes them.
    private static func signingSeed() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        var text = Data(bytes).base64EncodedString()
        while text.hasSuffix("=") {
            text.removeLast()
        }
        return text
    }

    /// Removes what a build that died before writing the manifest left in `folder`.
    private static func discard(_ folder: URL) throws(HarnessFailure) {
        guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else {
            return
        }
        do {
            try FileManager.default.removeItem(at: folder)
        } catch {
            /* FileManager throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "remove a partial Synapse template", path: folder.path(), reason: "\(error)")
        }
    }
}
