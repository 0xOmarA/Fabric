package import FabricCore
internal import FabricJSON
internal import Foundation

/// The large account of ES-B18 and ES-B19 (ES 1.13.1 `seeded(.largeAccount)`): a tuwunel database with 300 users and
/// 3,000 rooms, 200 of them encrypted with 300 members, and a recent message in every room.
///
/// The database is built once per machine by `Tests/Peers/seed/seed_large_account.py` against a server started from the
/// plain template, and cached as `.tools/templates/large-account-<SHA-256 of the script>/` (`db/` and the script's
/// `manifest.json`), so a changed script builds a new template and an unchanged one costs a clone. Each run starts a
/// server from an APFS clone of the cached database (`DatabaseSource.prebuilt`), where the seeded users' tokens are
/// still valid.
///
/// ```swift
/// let large = try await LargeAccount.prepare(suite: "system")
/// let instance = try await TuwunelInstance.start(large.variant)
/// let main = large.manifest.main
/// ```
package struct LargeAccount: Sendable {
    /// The variant whose instances start from the cached database.
    package let variant: InstanceVariant
    /// What the seed made.
    package let manifest: LargeAccountManifest

    /// The cached template, built first when this machine has none for the current script.
    package static func prepare(suite: String) async throws(HarnessFailure) -> LargeAccount {
        let environment = HarnessEnvironment.current
        let script = environment.peersDirectory.appending(path: "seed/seed_large_account.py", directoryHint: .notDirectory)
        let cache = try await cacheFolder(of: script, in: environment)
        let manifest = try LargeAccountManifest.read(cache.appending(path: "manifest.json", directoryHint: .notDirectory))
        let database = cache.appending(path: "db", directoryHint: .isDirectory)
        return LargeAccount(variant: InstanceVariant(suite: suite, database: .prebuilt(database)), manifest: manifest)
    }

    /// The finished cache folder for `script`: the existing one, or one built now and published by renaming, so two
    /// processes that build at once both end with a complete folder (the second discards its own).
    private static func cacheFolder(of script: URL, in environment: HarnessEnvironment) async throws(HarnessFailure) -> URL {
        let digest = try SeedDigest.of(script)
        let templates = environment.toolsDirectory.appending(path: "templates", directoryHint: .isDirectory)
        let final = templates.appending(path: "large-account-\(digest)", directoryHint: .isDirectory)
        let manager = FileManager.default
        if manager.fileExists(atPath: final.appending(path: "manifest.json").path(percentEncoded: false)) {
            return final
        }
        let partial = templates.appending(path: ".large-account-\(digest)-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        do {
            try manager.createDirectory(at: partial, withIntermediateDirectories: true)
        } catch {
            /* FileManager throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "create the large-account folder", path: partial.path(), reason: "\(error)")
        }
        do throws(HarnessFailure) {
            try await LargeAccountSeeder.seed(into: partial, script: script, environment: environment)
        } catch {
            try? manager.removeItem(at: partial)
            throw error
        }
        do {
            try manager.moveItem(at: partial, to: final)
        } catch {
            try? manager.removeItem(at: partial)
            guard manager.fileExists(atPath: final.appending(path: "manifest.json").path(percentEncoded: false)) else {
                throw .fileSystem(operation: "publish the large-account template", path: final.path(), reason: "\(error)")
            }
        }
        return final
    }
}

/// The users and rooms the seed made, as its manifest lists them.
package struct LargeAccountManifest: Sendable, Equatable {
    /// Every seeded user, the account under test first.
    package let users: [TestAccount]
    /// The account under test: a member of every room.
    package let main: TestAccount
    /// The counterpart of the measured traffic: a member of every encrypted room and of the direct rooms.
    package let peer: TestAccount
    /// The encrypted rooms, joined by every user.
    package let encryptedRooms: [RoomId]
    /// The small unencrypted rooms of the account and two other users.
    package let smallRooms: [RoomId]
    /// The two other members of each small room, in the order of `smallRooms`.
    package let smallRoomMembers: [[TestAccount]]
    /// The unencrypted rooms of the account and `peer` alone.
    package let directRooms: [RoomId]

    /// Every room of the account.
    package var rooms: [RoomId] {
        encryptedRooms + smallRooms + directRooms
    }

    /// Reads the manifest the seed script wrote at `file`.
    static func read(_ file: URL) throws(HarnessFailure) -> LargeAccountManifest {
        let bytes: Data
        do {
            bytes = try Data(contentsOf: file)
        } catch {
            /* Data(contentsOf:) throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "read the large-account manifest", path: file.path(), reason: "\(error)")
        }
        do throws(JSONDecodingError) {
            let root: JSONView
            do {
                root = try JSONDocument.parse(Array(bytes)).root
            } catch {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "large-account manifest is JSON")))
            }
            let users = try root.member("users").elements().map { user throws(JSONDecodingError) in
                TestAccount(
                    userID: try user.decode(UserId.self, at: "user_id"), deviceID: try user.decode(DeviceId.self, at: "device_id"),
                    accessToken: try user.decode(String.self, at: "access_token"), password: try user.decode(String.self, at: "password"))
            }
            let main = try root.decode(Int.self, at: "main")
            let peer = try root.decode(Int.self, at: "peer")
            guard users.indices.contains(main), users.indices.contains(peer) else {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "large-account manifest names its users")))
            }
            let smallRooms = try root.decode([RoomId].self, at: "small_rooms")
            let pairs = try root.decode([[Int]].self, at: "small_room_members")
            guard pairs.count == smallRooms.count, pairs.allSatisfy({ pair in pair.allSatisfy { users.indices.contains($0) } }) else {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "large-account manifest names the small rooms' members")))
            }
            return LargeAccountManifest(
                users: users, main: users[main], peer: users[peer], encryptedRooms: try root.decode([RoomId].self, at: "encrypted_rooms"),
                smallRooms: smallRooms, smallRoomMembers: pairs.map { pair in pair.map { users[$0] } },
                directRooms: try root.decode([RoomId].self, at: "direct_rooms"))
        } catch {
            throw .malformed(what: "large-account manifest", reason: "\(error)")
        }
    }
}

/// Builds the large-account database into a folder.
enum LargeAccountSeeder {
    /// How long the seed may take before it counts as hung.
    static let seedTimeout = Duration.seconds(3_600)

    /// Starts a server from the plain template, runs the seed script against it (the manifest goes to `folder`), stops
    /// the server cleanly and moves its database to `folder/db`.
    static func seed(into folder: URL, script: URL, environment: HarnessEnvironment) async throws(HarnessFailure) {
        guard FileManager.default.isExecutableFile(atPath: environment.python.path()) else {
            throw .toolMissing(name: "python", path: environment.python.path())
        }
        let instance = try await TuwunelInstance.start(InstanceVariant(suite: "seed"))
        let outcome: Result<Void, HarnessFailure>
        do throws(HarnessFailure) {
            try await run(script, against: instance, manifest: folder.appending(path: "manifest.json", directoryHint: .notDirectory), environment: environment)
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
    private static func run(_ script: URL, against instance: TuwunelInstance, manifest: URL, environment: HarnessEnvironment) async throws(HarnessFailure) {
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "seed-script")
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "seed-large-account", executable: environment.python,
                arguments: [
                    script.path(percentEncoded: false), "--homeserver", instance.serverURL.absoluteString, "--registration-token",
                    instance.registrationToken, "--manifest", manifest.path(percentEncoded: false),
                ],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": directory.path(percentEncoded: false)],
                logFile: directory.appending(path: "seed.log", directoryHint: .notDirectory)))
        switch await process.waitForExit(timeout: seedTimeout) {
        case .exited(0):
            return
        case .some(let exit):
            throw .processExited(name: "seed_large_account.py", exit: exit, logTail: process.logTail(lines: 40))
        case .none:
            process.closeInput()
            throw .timedOut(what: "seed_large_account.py")
        }
    }
}

/// The SHA-256 of the seed script that names the cache folder, from the system's `shasum` (the harness links no
/// hashing framework).
enum SeedDigest {
    /// The hex digest of `file`.
    static func of(_ file: URL) throws(HarnessFailure) -> String {
        let output = try CommandRunner.run("/usr/bin/shasum", ["-a", "256", file.path(percentEncoded: false)])
        let digest = output.standardOutput.prefix { !$0.isWhitespace }
        guard output.status == 0, digest.count == 64 else {
            throw .malformed(what: "shasum of \(file.lastPathComponent)", reason: output.text)
        }
        return String(digest)
    }
}
