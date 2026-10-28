internal import Foundation

/// Creates template databases and clones them into instance folders.
///
/// A template is what a fresh tuwunel leaves behind after a clean start and stop: the RocksDB folder with the
/// server name and, when configured, the admin room. Instances then start from an APFS clone (`cp -c -R`,
/// copy-on-write, a few milliseconds), which is what keeps a server start under a second (PLAN W0.5; a figure for
/// people, never a test oracle since owner decision 18).
struct TemplateBuilder: Sendable {
    /// Where tuwunel and the run folder are.
    let environment: HarnessEnvironment
    /// Launches the throwaway server that creates the database.
    let launcher: TuwunelLauncher

    /// The database folder of the template for `variant`, built now.
    func build(for variant: InstanceVariant, in runDirectory: URL) async throws(HarnessFailure) -> URL {
        let directory = runDirectory.appending(path: "templates/\(variant.templateKey)", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            /* FileManager throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "create template folder", path: directory.path(), reason: "\(error)")
        }
        let plain = InstanceVariant(serverName: variant.serverName, adminRoom: variant.adminRoom)
        let server = try await launcher.start(variant: plain, directory: directory, registrationToken: "template")
        await TuwunelLauncher.terminate(server.process)
        switch server.process.exit {
        case .exited(0):
            return directory.appending(path: "db", directoryHint: .isDirectory)
        case .some(let exit):
            throw .processExited(name: "template tuwunel", exit: exit, logTail: server.process.logTail(lines: 40))
        case .none:
            throw .timedOut(what: "the template server to stop")
        }
    }

    /// Clones `source` to `destination` with `cp -c -R`, which uses APFS copy-on-write.
    static func clone(_ source: URL, to destination: URL) throws(HarnessFailure) {
        let output = try CommandRunner.run("/bin/cp", ["-c", "-R", source.path(), destination.path()])
        guard output.status == 0 else {
            throw .fileSystem(operation: "clone template", path: source.path(), reason: output.text)
        }
    }
}
