internal import Foundation

/// The machine's cache of seeded tuwunel databases (ES 1.13.1 `seeded(...)`): each seed script under
/// `Tests/Peers/seed/` builds its database once per machine against a server started from the plain template, and the
/// result is kept as `.tools/templates/<name>-<SHA-256 of the script>/` (`db/` and the script's `manifest.json`), so a
/// changed script builds a new database and an unchanged one costs a clone.
///
/// A seeded database is a fixed set of accounts and rooms, so a test reads its manifest instead of writing history at
/// run time: the large account of ES-B18 and ES-B19 (`LargeAccount`) and the pagination history of the contract tests
/// (`PaginationHistory`).
enum SeedCache {
    /// The finished cache folder of `script` under the name `name`: the existing one, or one built now and published
    /// by renaming, so two processes that build at once both end with a complete folder (the second discards its own).
    /// Arguments other than the script's defaults (`arguments`, such as a large account's shape) and files the script
    /// runs (`namedAlsoBy`) name a folder of their own; none keep the folder name the script alone gives.
    static func folder(
        named name: String, script: URL, namedAlsoBy others: [URL] = [], arguments: [String] = [], environment: HarnessEnvironment
    ) async throws(HarnessFailure) -> URL {
        var parts = [try await SeedDigest.of(script)]
        for other in others {
            parts.append(try await SeedDigest.of(other))
        }
        let digest = parts.count == 1 && arguments.isEmpty ? parts[0] : MachineCache.digest(of: parts + arguments)
        let templates = environment.toolsDirectory.appending(path: "templates", directoryHint: .isDirectory)
        let final = templates.appending(path: "\(name)-\(digest)", directoryHint: .isDirectory)
        let manager = FileManager.default
        if manager.fileExists(atPath: final.appending(path: "manifest.json").path(percentEncoded: false)) {
            return final
        }
        let partial = templates.appending(path: ".\(name)-\(digest)-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        do {
            try manager.createDirectory(at: partial, withIntermediateDirectories: true)
        } catch {
            /* FileManager throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "create the \(name) folder", path: partial.path(), reason: "\(error)")
        }
        do throws(HarnessFailure) {
            try await SeedRun.seed(into: partial, script: script, arguments: arguments, name: name, environment: environment)
        } catch {
            try? manager.removeItem(at: partial)
            throw error
        }
        do {
            try manager.moveItem(at: partial, to: final)
        } catch {
            try? manager.removeItem(at: partial)
            guard manager.fileExists(atPath: final.appending(path: "manifest.json").path(percentEncoded: false)) else {
                throw .fileSystem(operation: "publish the \(name) template", path: final.path(), reason: "\(error)")
            }
        }
        return final
    }

    /// The bytes of the manifest in `folder`.
    static func manifest(in folder: URL, name: String) throws(HarnessFailure) -> Data {
        let file = folder.appending(path: "manifest.json", directoryHint: .notDirectory)
        do {
            return try Data(contentsOf: file)
        } catch {
            /* Data(contentsOf:) throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "read the \(name) manifest", path: file.path(), reason: "\(error)")
        }
    }
}

/// Builds one seeded database into a folder.
enum SeedRun {
    /// Starts a server from the plain template, runs the seed script against it (the manifest goes to `folder`), stops
    /// the server cleanly and moves its database to `folder/db`.
    static func seed(
        into folder: URL, script: URL, arguments: [String] = [], name: String, environment: HarnessEnvironment
    ) async throws(HarnessFailure) {
        guard FileManager.default.isExecutableFile(atPath: environment.python.path()) else {
            throw .toolMissing(name: "python", path: environment.python.path())
        }
        let instance = try await TuwunelInstance.start(InstanceVariant(suite: "seed"))
        let outcome: Result<Void, HarnessFailure>
        do throws(HarnessFailure) {
            try await run(
                script, arguments: arguments, name: name, against: instance, manifest: folder.appending(path: "manifest.json", directoryHint: .notDirectory),
                environment: environment)
            outcome = .success(())
        } catch {
            outcome = .failure(error)
        }
        await instance.stop(retaining: .keep)
        if case .failure(let error) = outcome {
            throw error
        }
        guard case .exited(0) = instance.process.exit else {
            throw .processExited(
                name: "seeding tuwunel", exit: instance.process.exit ?? .exited(-1), logTail: instance.process.logTail(lines: 40))
        }
        do {
            try FileManager.default.moveItem(at: instance.databaseDirectory, to: folder.appending(path: "db", directoryHint: .isDirectory))
            try FileManager.default.removeItem(at: instance.directory)
        } catch {
            /* FileManager throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "keep the seeded database", path: instance.databaseDirectory.path(), reason: "\(error)")
        }
    }

    /// Runs the seed script against `instance` and waits for it to finish.
    private static func run(
        _ script: URL, arguments: [String], name: String, against instance: TuwunelInstance, manifest: URL, environment: HarnessEnvironment
    ) async throws(HarnessFailure) {
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "seed-script")
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "seed-\(name)", executable: environment.python,
                arguments: [
                    script.path(percentEncoded: false), "--homeserver", instance.serverURL.absoluteString, "--registration-token",
                    instance.registrationToken, "--manifest", manifest.path(percentEncoded: false),
                ] + arguments,
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": directory.path(percentEncoded: false)],
                logFile: directory.appending(path: "seed.log", directoryHint: .notDirectory)))
        let exit = try await process.waitForExit()
        guard exit == .exited(0) else {
            throw .processExited(name: script.lastPathComponent, exit: exit, logTail: process.logTail(lines: 40))
        }
    }
}

/// The SHA-256 of the seed script that names the cache folder, from the system's `shasum` (the harness links no
/// hashing framework).
enum SeedDigest {
    /// The hex digest of `file`.
    static func of(_ file: URL) async throws(HarnessFailure) -> String {
        let output = try await CommandRunner.run("/usr/bin/shasum", ["-a", "256", file.path(percentEncoded: false)])
        let digest = output.standardOutput.prefix { !$0.isWhitespace }
        guard output.status == 0, digest.count == 64 else {
            throw .malformed(what: "shasum of \(file.lastPathComponent)", reason: output.text)
        }
        return String(digest)
    }
}
