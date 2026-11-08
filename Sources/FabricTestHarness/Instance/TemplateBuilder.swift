internal import Foundation

/// Creates template databases and clones them into instance folders.
///
/// A template is what a fresh tuwunel leaves behind after a clean start, the operator's registration and a clean
/// stop, settled by one more start and stop: the RocksDB folder with the server name, the operator account and, when
/// configured, the admin room, plus the manifest naming the operator (`TemplateManifest`). Instances then start from
/// an APFS clone (`clonefile(2)`, copy-on-write, one system call for the whole folder and no process spawned), which
/// is what keeps a server start under a second (PLAN W0.5; a figure for people, never a test oracle since owner
/// decision 18).
///
/// The settling start matters for every clone: tuwunel's stop leaves what the first run wrote (about 40 KB for the
/// operator and the admin room) in RocksDB's write-ahead log, and a database opened with a filled log replays it and
/// flushes it into tables of its 135 column families before it serves. A clone of an unsettled template paid that at
/// every start (0.7 to 1.0 s from launch to listening on this machine); the settling start pays it once, into the
/// template, and a clone of the settled template listened after 0.17 to 0.26 s in the same measurement.
struct TemplateBuilder: Sendable {
    /// Where tuwunel and the run folder are.
    let environment: HarnessEnvironment
    /// Launches the throwaway server that creates the database.
    let launcher: TuwunelLauncher

    /// The password of every template's operator account: a throwaway server's credential, kept in its manifest.
    static let operatorPassword = "fabric-test-operator"
    /// The localpart of every template's operator account.
    static let operatorLocalpart = "operator"
    /// The registration token of the throwaway server that builds a template.
    static let registrationToken = "template"

    /// The steps of `build`, part of the recipe, so a template built by other steps is never reused.
    static let steps = "start, register the operator, stop, start, stop, write the manifest"

    /// What a template of `configuration` is made from besides the tuwunel binary, so the cache names a new template
    /// when any of it changes (`TemplateStore.folder(for:environment:)`): the configuration the building server runs
    /// (rendered for a stand-in folder, as the real folder differs per machine), the build's steps, the operator's
    /// localpart and password, and the fields of the operator manifest.
    static func recipe(for configuration: ServerConfiguration) throws(HarnessFailure) -> [String] {
        let rendered = try TuwunelConfiguration(
            configuration: plain(configuration), directory: URL(filePath: "/template", directoryHint: .isDirectory), port: nil,
            registrationToken: registrationToken
        ).rendered()
        return [rendered, steps, operatorLocalpart, operatorPassword, TemplateManifest.Field.allCases.map(\.rawValue).joined(separator: ",")]
    }

    /// The configuration of the server that builds the template of `configuration`: only what a fresh database
    /// holds, its server name and admin room.
    private static func plain(_ configuration: ServerConfiguration) -> ServerConfiguration {
        ServerConfiguration(serverName: configuration.serverName, adminRoom: configuration.adminRoom)
    }

    /// Builds the template of `configuration` into `folder`, which must not exist yet: starts a plain server of its
    /// server name and admin room there, registers the operator account first (so `grant_admin_to_first_user` makes
    /// it the admin and, with the admin room, a member of it), stops the server, starts and stops it once more to
    /// settle the database, and writes the operator manifest last.
    ///
    /// Every template has its operator, even one without an admin room, so no test's user is ever a server's first
    /// user: on a shared server the first registration would otherwise make one tenant's user an admin.
    func build(for configuration: ServerConfiguration, into folder: URL) async throws(HarnessFailure) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            /* FileManager throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "create template folder", path: folder.path(), reason: "\(error)")
        }
        let token = Self.registrationToken
        let server = try await launcher.start(configuration: Self.plain(configuration), directory: folder, registrationToken: token)
        let registered: Result<TestAccount, HarnessFailure>
        do throws(HarnessFailure) {
            registered = .success(
                try await RawUIARegistration(http: HarnessHTTP(baseURL: server.baseURL), registrationToken: token)
                    .register(localpart: Self.operatorLocalpart, password: Self.operatorPassword))
        } catch {
            registered = .failure(error)
        }
        await TuwunelLauncher.terminate(server.process)
        let account = try registered.get()
        try await Self.expectCleanExit(of: server)
        let settling = try await launcher.start(configuration: Self.plain(configuration), directory: folder, registrationToken: token)
        await TuwunelLauncher.terminate(settling.process)
        try await Self.expectCleanExit(of: settling)
        try TemplateManifest.write(account, into: folder)
    }

    /// Fails unless the stopped template server `server` exited with status 0, which is what leaves its database
    /// whole.
    private static func expectCleanExit(of server: TuwunelLauncher.Running) async throws(HarnessFailure) {
        let exit = await server.process.exited()
        guard exit == .exited(0) else {
            throw .processExited(name: "template tuwunel", exit: exit, logTail: server.process.logTail(lines: 40))
        }
    }

    /// Removes what a builder that died before writing the manifest left in `folder`, so the build starts clean.
    func discardPartial(_ folder: URL) throws(HarnessFailure) {
        guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else {
            return
        }
        do {
            try FileManager.default.removeItem(at: folder)
        } catch {
            /* FileManager throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "remove a partial template", path: folder.path(), reason: "\(error)")
        }
    }

    /// Clones the folder `source` to `destination`, which must not exist yet, with `clonefile(2)` (APFS
    /// copy-on-write).
    static func clone(_ source: URL, to destination: URL) throws(HarnessFailure) {
        let from = fileSystemPath(of: source)
        let to = fileSystemPath(of: destination)
        switch KernelCalls.clone(from, to: to) {
        case .cloned:
            return
        case .failed(let reason):
            throw .fileSystem(operation: "clone template to \(to)", path: from, reason: reason)
        }
    }

    /// The path of `url` without the trailing slash a folder URL carries: `clonefile(2)` refuses a destination
    /// written as a folder that does not exist yet.
    private static func fileSystemPath(of url: URL) -> String {
        let path = url.path(percentEncoded: false)
        guard path.count > 1, path.hasSuffix("/") else {
            return path
        }
        return String(path.dropLast())
    }
}
