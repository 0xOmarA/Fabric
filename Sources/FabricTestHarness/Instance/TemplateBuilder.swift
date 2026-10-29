internal import Foundation

/// Creates template databases and clones them into instance folders.
///
/// A template is what a fresh tuwunel leaves behind after a clean start and stop: the RocksDB folder with the
/// server name and, when configured, the admin room. Instances then start from an APFS clone (`clonefile(2)`,
/// copy-on-write, one system call for the whole folder and no process spawned), which is what keeps a server start
/// under a second (PLAN W0.5; a figure for people, never a test oracle since owner decision 18).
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
        let exit = await server.process.exited()
        guard exit == .exited(0) else {
            throw .processExited(name: "template tuwunel", exit: exit, logTail: server.process.logTail(lines: 40))
        }
        return directory.appending(path: "db", directoryHint: .isDirectory)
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
