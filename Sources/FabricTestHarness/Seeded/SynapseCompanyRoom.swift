package import FabricCore
internal import FabricJSON
package import Foundation

/// One encrypted room of a company's shape seeded into Synapse (`Tests/Peers/seed/seed_company_room.py`) for the
/// large-room send measurement: the account under test and colleagues with uploaded device keys, in four groups (see the
/// script), built once per machine, Synapse build and shape, and cloned by every start: `SynapseInstance.start(room.options)`.
/// `resetIdentities(on:)` gives the `changing` group new identities on a running instance (`reset_identities.py`).
package struct SynapseCompanyRoom: Sendable {
    /// The seeded folder.
    package let folder: URL
    /// What the script made.
    package let manifest: CompanyRoomManifest

    /// The server name of every seeded Synapse.
    package static let serverName = "synapse.test"

    /// The options of an instance of the room: the seeded database, everything else the test default.
    package var options: SynapseOptions {
        SynapseOptions(serverName: Self.serverName, database: .prebuilt(folder))
    }

    /// The manifest file, which the reset script reads.
    package var manifestFile: URL {
        folder.appending(path: "manifest.json", directoryHint: .notDirectory)
    }

    /// How the room is made up.
    package struct Shape: Sendable, Hashable {
        /// Colleagues, besides the account under test.
        package var colleagues: Int
        /// Devices per colleague.
        package var devices: Int
        /// Colleagues never cross-signed.
        package var unsigned: Int
        /// Cross-signed colleagues with only their first device signed.
        package var halfSigned: Int
        /// Colleagues whose identity changes during the measurement.
        package var changing: Int

        /// A shape.
        package init(colleagues: Int, devices: Int, unsigned: Int, halfSigned: Int, changing: Int) {
            self.colleagues = colleagues
            self.devices = devices
            self.unsigned = unsigned
            self.halfSigned = halfSigned
            self.changing = changing
        }

        /// The measurement's room: 300 colleagues with two devices each, 60 never cross-signed, 30 with an unsigned
        /// second device, 10 who change identity.
        package static let company = Shape(colleagues: 300, devices: 2, unsigned: 60, halfSigned: 30, changing: 10)

        /// The script's arguments for the shape.
        var arguments: [String] {
            [
                "--users", String(colleagues), "--devices", String(devices), "--unsigned", String(unsigned), "--half-signed", String(halfSigned),
                "--changing", String(changing),
            ]
        }
    }

    /// The seeded room of `shape`, seeded now when this machine has none for the current Synapse and script.
    package static func prepare(_ shape: Shape = .company) async throws(HarnessFailure) -> SynapseCompanyRoom {
        let environment = HarnessEnvironment.current
        let script = environment.peersDirectory.appending(path: "seed/seed_company_room.py", directoryHint: .notDirectory)
        let synapse = try SynapseTemplateStore.folder(serverName: serverName, environment: environment).lastPathComponent
        let digest = MachineCache.digest(of: [try await SeedDigest.of(script), synapse] + shape.arguments)
        let folder = environment.cacheDirectory.appending(path: "synapse-seeds/company-room-\(digest)", directoryHint: .isDirectory)
        let seedsFolder = try HarnessPool.createDirectory(folder.deletingLastPathComponent())
        let lock = try await RunFolderLock.acquire(seedsFolder.appending(path: "\(folder.lastPathComponent).lock"))
        defer { lock.release() }
        let manifestFile = folder.appending(path: "manifest.json", directoryHint: .notDirectory)
        if !FileManager.default.fileExists(atPath: manifestFile.path(percentEncoded: false)) {
            try await SeededSynapse.seed(
                name: "seed-synapse-company-room", script: script, arguments: shape.arguments, serverName: serverName, into: folder,
                environment: environment)
        }
        let manifest = try CompanyRoomManifest.read(try SeedCache.manifest(in: folder, name: "Synapse company room"))
        return SynapseCompanyRoom(folder: folder, manifest: manifest)
    }

    /// Gives the `changing` colleagues new identities on the running `instance`.
    package func resetIdentities(on instance: SynapseInstance) async throws(HarnessFailure) {
        let environment = HarnessEnvironment.current
        let script = environment.peersDirectory.appending(path: "seed/reset_identities.py", directoryHint: .notDirectory)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "reset-identities", executable: environment.python,
                arguments: [
                    script.path(percentEncoded: false), "--homeserver", instance.baseURL.absoluteString, "--manifest",
                    manifestFile.path(percentEncoded: false),
                ],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1"],
                logFile: instance.directory.appending(path: "reset-identities.log", directoryHint: .notDirectory)))
        let exit = try await process.waitForExit()
        guard exit == .exited(0) else {
            throw .processExited(name: script.lastPathComponent, exit: exit, logTail: process.logTail(lines: 40))
        }
    }
}

/// What `seed_company_room.py` made.
package struct CompanyRoomManifest: Sendable {
    /// The account under test.
    package let main: TestAccount
    /// The encrypted room.
    package let room: RoomId
    /// The colleagues, in the script's order.
    package let colleagues: [Colleague]
    /// The colleagues' indexes per group: `changing`, `half_signed`, `unsigned`, `signed`.
    package let groups: [String: [Int]]

    /// One colleague.
    package struct Colleague: Sendable {
        /// The user.
        package let user: UserId
        /// The devices.
        package let devices: [DeviceId]
    }

    /// The group of the colleague at `index`.
    package func group(of index: Int) -> String {
        groups.first { $0.value.contains(index) }?.key ?? "unknown"
    }

    /// Reads the manifest from its bytes.
    static func read(_ bytes: Data) throws(HarnessFailure) -> CompanyRoomManifest {
        do throws(JSONDecodingError) {
            let root: JSONView
            do {
                root = try JSONDocument.parse(Array(bytes)).root
            } catch {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "company-room manifest is JSON")))
            }
            let main = try root.member("main")
            let colleagues = try root.member("colleagues").elements().map { person throws(JSONDecodingError) -> Colleague in
                Colleague(
                    user: try person.decode(UserId.self, at: "user_id"),
                    devices: try person.member("devices").elements().map { device throws(JSONDecodingError) in
                        try device.decode(DeviceId.self, at: "device_id")
                    })
            }
            var groups: [String: [Int]] = [:]
            for name in ["changing", "half_signed", "unsigned", "signed"] {
                groups[name] = try root.member("groups").decode([Int].self, at: JSONKey(name))
            }
            return CompanyRoomManifest(
                main: TestAccount(
                    userID: try main.decode(UserId.self, at: "user_id"), deviceID: try main.decode(DeviceId.self, at: "device_id"),
                    accessToken: try main.decode(String.self, at: "access_token"), password: try main.decode(String.self, at: "password")),
                room: try root.decode(RoomId.self, at: "room"), colleagues: colleagues, groups: groups)
        } catch {
            throw .malformed(what: "company-room manifest", reason: "\(error)")
        }
    }
}

/// Seeding a Synapse from its template with one script, shared by the seeded Synapse fixtures.
enum SeededSynapse {
    /// Runs `script` with `arguments` against a Synapse started from the template in a partial folder next to `folder`,
    /// stops it, keeps its database, operator and the script's `manifest.json`, and moves the partial folder to `folder`.
    static func seed(
        name: String, script: URL, arguments: [String], serverName: String, into folder: URL, environment: HarnessEnvironment
    ) async throws(HarnessFailure) {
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
                        name: name, executable: environment.python,
                        arguments: [
                            script.path(percentEncoded: false), "--homeserver", started.running.configuration.baseURL.absoluteString,
                            "--registration-token", token, "--manifest", partial.appending(path: "manifest.json").path(percentEncoded: false),
                        ] + arguments,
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
