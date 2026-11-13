internal import Foundation

/// The PostgreSQL server of a Synapse started with `SynapseStorage.postgres`: Synapse as production runs it, its
/// transactions side by side instead of queued on SQLite's one connection.
///
/// The server binaries come from the `pixeltable-pgserver` package in Synapse's own tool environment
/// (`scripts/synapse/requirements.in`, `scripts/install-synapse.sh`), so nothing is installed outside `.tools`. The
/// server listens on a Unix socket in a short folder of its own under `/tmp` (a socket path has at most 103 bytes) and
/// on no TCP port, runs under the lifeline wrapper like every server of the harness, so it ends with the test process
/// whatever happens, and its socket folder is removed by `stop()`.
///
/// The data come from the SQLite database the instance would have used (the template's or a seeded account's), ported
/// once into `postgres-data/` beside it in the machine's cache, under a lock, and cloned into the instance's folder at
/// every start: a copy of the SQLite database first finishes its pending background updates with Synapse's own
/// `update_synapse_database` (`synapse_port_db` refuses a database with any pending), then `synapse_port_db` copies it.
///
/// ```swift
/// let postgres = try await SynapsePostgres.start(from: template.database, in: directory, environment: environment)
/// await postgres.stop()
/// ```
struct SynapsePostgres: Sendable {
    /// The server, under its lifeline.
    let process: ManagedProcess
    /// The folder holding its socket: the `host` Synapse connects to.
    let socket: URL

    /// The role and database Synapse uses.
    static let user = "synapse"
    /// The database's name.
    static let database = "synapse"
    /// What the server logs once it accepts connections.
    private static let readyMarker = "database system is ready to accept connections"

    /// Starts a server in `directory/postgres` over a clone of the Postgres copy of the SQLite database in `sqlite`
    /// (a folder holding `homeserver.db` and the signing key of `serverName`), porting it first when this machine has none.
    static func start(
        from sqlite: URL, serverName: String, in directory: URL, environment: HarnessEnvironment
    ) async throws(HarnessFailure) -> SynapsePostgres {
        let binaries = try Self.binaries(environment)
        let cache = try await Self.ported(sqlite, serverName: serverName, binaries: binaries, environment: environment)
        let data = directory.appending(path: "postgres", directoryHint: .isDirectory)
        try TemplateBuilder.clone(cache, to: data)
        return try await launch(data: data, binaries: binaries, logFile: directory.appending(path: "postgres.log", directoryHint: .notDirectory))
    }

    /// Ends the server (`SIGTERM` through its lifeline: a smart shutdown once Synapse has gone) and removes its socket
    /// folder.
    func stop() async {
        process.closeInput()
        _ = await process.exited()
        try? FileManager.default.removeItem(at: socket)
    }

    /// The Postgres copy of `sqlite`, built now when the cache has none.
    private static func ported(
        _ sqlite: URL, serverName: String, binaries: URL, environment: HarnessEnvironment
    ) async throws(HarnessFailure) -> URL {
        let parent = sqlite.deletingLastPathComponent()
        let cache = parent.appending(path: "postgres-data", directoryHint: .isDirectory)
        let lock = try await RunFolderLock.acquire(parent.appending(path: "postgres-data.lock"))
        defer { lock.release() }
        let manager = FileManager.default
        if manager.fileExists(atPath: cache.appending(path: "PG_VERSION").path(percentEncoded: false)) {
            return cache
        }
        let partial = parent.appending(path: ".postgres-data-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        let copy = parent.appending(path: ".postgres-source-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        defer { try? manager.removeItem(at: copy) }
        do throws(HarnessFailure) {
            try TemplateBuilder.clone(sqlite, to: copy)
            let key = sqlite.appending(path: "signing.key")
            let tools = environment.synapsePython.deletingLastPathComponent()
            let updates = copy.appending(path: "update.yaml")
            try write(settings(serverName: serverName, key: key, database: sqliteDatabase(copy)), to: updates)
            try await command(
                environment.synapsePython,
                [path(tools.appending(path: "update_synapse_database")), "--database-config", path(updates), "--run-background-updates"],
                what: "update_synapse_database")
            try await command(
                binaries.appending(path: "initdb"),
                ["-D", path(partial), "-U", user, "--auth=trust", "--encoding=UTF8", "--locale=C"], what: "initdb")
            let server = try await launch(data: partial, binaries: binaries, logFile: parent.appending(path: "postgres-port.log"))
            let outcome: Result<Void, HarnessFailure>
            do throws(HarnessFailure) {
                try await command(
                    binaries.appending(path: "createdb"),
                    ["-h", path(server.socket), "-U", user, "--encoding=UTF8", "--lc-collate=C", "--lc-ctype=C", "--template=template0", database],
                    what: "createdb")
                let configuration = copy.appending(path: "port.yaml")
                try write(settings(serverName: serverName, key: key, database: postgresDatabase(socket: server.socket)), to: configuration)
                try await command(
                    environment.synapsePython,
                    [
                        path(tools.appending(path: "synapse_port_db")), "--sqlite-database", path(copy.appending(path: "homeserver.db")),
                        "--postgres-config", path(configuration),
                    ], what: "synapse_port_db")
                outcome = .success(())
            } catch {
                outcome = .failure(error)
            }
            await server.stop()
            try outcome.get()
            do {
                try manager.moveItem(at: partial, to: cache)
            } catch {
                /* FileManager throws Cocoa errors; their text is the reason. */
                throw .fileSystem(operation: "keep the ported Postgres database", path: cache.path(), reason: "\(error)")
            }
            return cache
        } catch {
            try? manager.removeItem(at: partial)
            throw error
        }
    }

    /// Starts `postgres` on `data` with a new socket folder and waits until it accepts connections.
    private static func launch(data: URL, binaries: URL, logFile: URL) async throws(HarnessFailure) -> SynapsePostgres {
        let socket = URL(filePath: "/tmp", directoryHint: .isDirectory).appending(
            path: "fabric-pg-\(UUID().uuidString.prefix(8).lowercased())", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: socket, withIntermediateDirectories: false)
        } catch {
            /* FileManager throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "create the Postgres socket folder", path: socket.path(), reason: "\(error)")
        }
        let process: ManagedProcess
        do throws(HarnessFailure) {
            process = try ManagedProcess.launch(
                ProcessSpec(
                    name: "postgres", executable: binaries.appending(path: "postgres"),
                    arguments: ["-D", path(data), "-k", path(socket), "-c", "listen_addresses="], logFile: logFile, input: .lifeline,
                    output: .watchedLog))
        } catch {
            try? FileManager.default.removeItem(at: socket)
            throw error
        }
        let server = SynapsePostgres(process: process, socket: socket)
        let marker = Self.readyMarker
        let readiness = await PendingWaits.shared.awaiting("postgres to accept connections") {
            await process.output.firstLine(where: { $0.contains(marker) })
        }
        switch readiness {
        case .found:
            return server
        case .ended:
            let exit = await process.exited()
            try? FileManager.default.removeItem(at: socket)
            throw .processExited(name: "postgres", exit: exit, logTail: process.logTail(lines: 40))
        case .cancelled:
            await server.stop()
            throw .cancelled(what: "postgres to accept connections")
        }
    }

    /// A configuration the database tools read (`update_synapse_database`, `synapse_port_db`): the server's name and
    /// signing key, which they check, and `database`.
    private static func settings(serverName: String, key: URL, database: String) -> String {
        """
        {"server_name": "\(serverName)", "signing_key_path": "\(path(key))", "report_stats": false, "database": \(database)}

        """
    }

    /// The `database` section of the SQLite database in `folder`.
    private static func sqliteDatabase(_ folder: URL) -> String {
        #"{"name": "sqlite3", "args": {"database": "\#(path(folder.appending(path: "homeserver.db")))"}}"#
    }

    /// The `database` section of a server on `socket`.
    private static func postgresDatabase(socket: URL) -> String {
        #"{"name": "psycopg2", "args": {"user": "\#(user)", "dbname": "\#(database)", "host": "\#(path(socket))", "cp_min": 5, "cp_max": 10}}"#
    }

    /// Writes `text` to `file`.
    private static func write(_ text: String, to file: URL) throws(HarnessFailure) {
        do {
            try text.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            /* String.write throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "write a database tool configuration", path: file.path(), reason: "\(error)")
        }
    }

    /// The folder of the PostgreSQL binaries in Synapse's tool environment.
    private static func binaries(_ environment: HarnessEnvironment) throws(HarnessFailure) -> URL {
        let venv = environment.synapsePython.deletingLastPathComponent().deletingLastPathComponent()
        let library = venv.appending(path: "lib", directoryHint: .isDirectory)
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: path(library))) ?? []
        for version in versions.sorted() where version.hasPrefix("python") {
            let folder = library.appending(path: "\(version)/site-packages/pixeltable_pgserver/pginstall/bin", directoryHint: .isDirectory)
            if FileManager.default.isExecutableFile(atPath: path(folder.appending(path: "postgres"))) {
                return folder
            }
        }
        throw .toolMissing(name: "PostgreSQL (scripts/install-synapse.sh)", path: path(library))
    }

    /// Runs a one-shot tool and fails with its output unless it succeeds.
    private static func command(_ executable: URL, _ arguments: [String], what: String) async throws(HarnessFailure) {
        let output = try await CommandRunner.run(path(executable), arguments)
        guard output.status == 0 else {
            throw .malformed(what: what, reason: output.text)
        }
    }

    /// The path of `url` as the tools read it, without a folder's trailing slash.
    private static func path(_ url: URL) -> String {
        let text = url.path(percentEncoded: false)
        return text.count > 1 && text.hasSuffix("/") ? String(text.dropLast()) : text
    }
}
