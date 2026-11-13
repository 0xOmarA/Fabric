package import Foundation

/// A large account seeded into Synapse (`Tests/Peers/seed/seed_large_account_synapse.py`, the large account of
/// `seed_large_account.py` in a shape of the caller's choosing), built once per machine, Synapse build and shape, and
/// cloned by every start: `SynapseInstance.start(account.options)`.
///
/// Seeding Synapse on SQLite is slow (the first-sync measurement's 500 rooms and 8,350 joins take over ten minutes on
/// a busy Mac), which is why the database is kept: `cacheDirectory/synapse-seeds/large-account-<digest>/` holds `db/`,
/// `operator.json` and the script's `manifest.json`.
package struct SynapseLargeAccount: Sendable {
    /// The seeded folder.
    package let folder: URL
    /// What the script made.
    package let manifest: LargeAccountManifest

    /// The server name of every seeded Synapse.
    package static let serverName = "synapse.test"

    /// The options of an instance of the account: the seeded database, everything else the test default.
    package var options: SynapseOptions {
        SynapseOptions(serverName: Self.serverName, database: .prebuilt(folder))
    }

    /// How large the account is.
    package struct Shape: Sendable, Hashable {
        /// Users, the account under test and its peer among them.
        package var users: Int
        /// Rooms in all.
        package var rooms: Int
        /// Encrypted rooms, each joined by every user: the large rooms.
        package var encryptedRooms: Int
        /// Direct rooms of the account and its peer.
        package var directRooms: Int

        /// A shape.
        package init(users: Int, rooms: Int, encryptedRooms: Int, directRooms: Int) {
            self.users = users
            self.rooms = rooms
            self.encryptedRooms = encryptedRooms
            self.directRooms = directRooms
        }

        /// The first-sync measurement's account: 500 rooms, 50 of them encrypted with 150 members each, 20 direct
        /// rooms, and 430 small rooms of three members.
        package static let firstSyncMeasurement = Shape(users: 150, rooms: 500, encryptedRooms: 50, directRooms: 20)

        /// The script's arguments for the shape.
        var arguments: [String] {
            [
                "--users", String(users), "--rooms", String(rooms), "--encrypted-rooms", String(encryptedRooms), "--direct-rooms",
                String(directRooms),
            ]
        }
    }

    /// The seeded account of `shape`, seeded now when this machine has none for the current Synapse and script.
    package static func prepare(_ shape: Shape = .firstSyncMeasurement) async throws(HarnessFailure) -> SynapseLargeAccount {
        let environment = HarnessEnvironment.current
        let seeds = environment.peersDirectory.appending(path: "seed", directoryHint: .isDirectory)
        let wrapper = seeds.appending(path: "seed_large_account_synapse.py", directoryHint: .notDirectory)
        let base = seeds.appending(path: "seed_large_account.py", directoryHint: .notDirectory)
        let synapse = try SynapseTemplateStore.folder(serverName: serverName, environment: environment).lastPathComponent
        let digest = MachineCache.digest(
            of: [try await SeedDigest.of(wrapper), try await SeedDigest.of(base), synapse] + shape.arguments)
        let folder = environment.cacheDirectory.appending(path: "synapse-seeds/large-account-\(digest)", directoryHint: .isDirectory)
        let seedsFolder = try HarnessPool.createDirectory(folder.deletingLastPathComponent())
        let lock = try await RunFolderLock.acquire(seedsFolder.appending(path: "\(folder.lastPathComponent).lock"))
        defer { lock.release() }
        let manifestFile = folder.appending(path: "manifest.json", directoryHint: .notDirectory)
        if !FileManager.default.fileExists(atPath: manifestFile.path(percentEncoded: false)) {
            try await seed(shape, script: wrapper, into: folder, environment: environment)
        }
        let manifest = try LargeAccountManifest.read(try SeedCache.manifest(in: folder, name: "Synapse large account"))
        return SynapseLargeAccount(folder: folder, manifest: manifest)
    }

    /// Seeds `shape` into a Synapse started from the template in a partial folder next to `folder`, stops it, keeps its
    /// database, operator and manifest, and moves the partial folder to `folder`.
    private static func seed(_ shape: Shape, script: URL, into folder: URL, environment: HarnessEnvironment) async throws(HarnessFailure) {
        let manager = FileManager.default
        let partial = folder.deletingLastPathComponent().appending(
            path: ".\(folder.lastPathComponent)-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        do throws(HarnessFailure) {
            do {
                try manager.createDirectory(at: partial, withIntermediateDirectories: true)
            } catch {
                /* FileManager throws Cocoa errors; their text is the reason. */
                throw .fileSystem(operation: "create the seed folder", path: partial.path(), reason: "\(error)")
            }
            let started = try await SynapseLauncher(environment: environment)
                .startFromTemplate(options: SynapseOptions(serverName: serverName), directory: partial)
            let outcome: Result<Void, HarnessFailure>
            do throws(HarnessFailure) {
                guard let token = started.registrationToken else {
                    throw .invalidVariant(reason: "seeding registers with a token")
                }
                let process = try ManagedProcess.launch(
                    ProcessSpec(
                        name: "seed-synapse-large-account", executable: environment.python,
                        arguments: [
                            script.path(percentEncoded: false), "--homeserver", started.running.configuration.baseURL.absoluteString,
                            "--registration-token", token, "--manifest", partial.appending(path: "manifest.json").path(percentEncoded: false),
                        ] + shape.arguments,
                        environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1"],
                        logFile: partial.appending(path: "seed.log", directoryHint: .notDirectory)))
                let exit = try await process.waitForExit()
                guard exit == .exited(0) else {
                    throw .processExited(name: script.lastPathComponent, exit: exit, logTail: process.logTail(lines: 40))
                }
                outcome = .success(())
            } catch {
                outcome = .failure(error)
            }
            await SynapseLauncher.terminate(started.running.process)
            try outcome.get()
            try TemplateManifest.write(started.operatorAccount, into: partial)
            do {
                try? manager.removeItem(at: folder)
                try manager.moveItem(at: partial, to: folder)
            } catch {
                /* FileManager throws Cocoa errors; their text is the reason. */
                throw .fileSystem(operation: "publish the seeded Synapse", path: folder.path(), reason: "\(error)")
            }
        } catch {
            try? manager.removeItem(at: partial)
            throw error
        }
    }
}
