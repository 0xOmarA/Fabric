import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricNet
import FabricStore
import FabricTestHarness
import FabricTestTime
import Foundation

/// tuwunel with the fault proxy in front of it, and one Fabric device of alice whose requests go through the
/// proxy and a `ChunkHoldingSender`; other clients (raw requests, nio) talk to tuwunel directly. The coordinator and
/// the device run on one manual time source and the proxy on its virtual clock, so no deadline, backoff or proxy
/// timer passes on real time.
struct BackupScenario: Sendable {
    /// The server.
    let server: ScenarioServer
    /// The proxy in front of it for Fabric's requests.
    let proxy: FaultProxy
    /// Fabric's user.
    let alice: TestAccount
    /// The sender of every Fabric request.
    let sender: ChunkHoldingSender
    /// Fabric's device.
    let device: BackupDevice

    /// Runs `body` against a fresh server, proxy, coordinator and device whose backup upload sends
    /// `uploadLimits.sessionsPerChunk` sessions per chunk, with the device's keys published, and tears everything down.
    static func with<Result: Sendable>(
        uploadLimits: BackupUploadLimits = .standard, _ body: @Sendable (BackupScenario) async throws -> Result
    ) async throws -> Result {
        let server = try await ScenarioServer.open(.standard)
        let proxy: FaultProxy
        let alice: TestAccount
        do {
            proxy = try await server.proxy(clock: .virtual)
            alice = try await server.registerUser(prefix: "alice")
        } catch {
            await server.close(retaining: .keep)
            throw error
        }
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let time = ManualTimeSource()
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: homeserver),
                credentials: StaticToken(token: AccessToken(alice.accessToken)),
                transport: URLSessionTransport(appVersion: "test"), time: time.timeSource, spill: .memoryOnly))
        let (observations, network) = AsyncStream.makeStream(of: NetworkObservation.self)
        let result: Swift.Result<Result, any Error> = await withTaskGroup(of: Void.self) { group in
            group.addTask { await coordinator.follow(observations) }
            let result: Swift.Result<Result, any Error>
            do {
                let sender = ChunkHoldingSender(upstream: coordinator)
                let device = try await BackupDevice.create(
                    user: alice.userID, device: alice.deviceID, account: account, sender: sender, time: time, uploadLimits: uploadLimits)
                try await device.settle()
                result = .success(try await body(BackupScenario(server: server, proxy: proxy, alice: alice, sender: sender, device: device)))
            } catch {
                result = .failure(error)
            }
            network.finish()
            await group.waitForAll()
            return result
        }
        return try await server.close(proxy, after: result)
    }

    /// Registers another user.
    func register(_ prefix: String) async throws -> TestAccount {
        try await server.registerUser(prefix: prefix)
    }

    /// Starts a nio peer as `account` with the EI peer extensions.
    func nio(_ account: TestAccount) async throws -> NioPeer {
        let extensions = HarnessEnvironment.current.peersDirectory.appending(path: "EI", directoryHint: .isDirectory)
        return try await NioPeer.start(account: account, homeserver: server.serverURL, extensions: [extensions])
    }

    /// Sends a raw request as `account` straight to tuwunel and returns the response body.
    @discardableResult
    func raw(_ method: FabricTestHarness.HTTPMethod, _ path: String, body: JSONValue? = nil, as account: TestAccount) async throws -> JSONValue {
        let response = try await server.request(RawAdminRequest(method: method, path: path, body: body), as: account)
            .requiring(status: 200..<300, path: path)
        return try response.document().root.value()
    }

    /// Creates a backup version for `account` as another client would, unsigned, with `key`'s public key.
    func createVersion(for key: BackupPrivateKey, as account: TestAccount) async throws -> String {
        let path = "/_matrix/client/v3/room_keys/version"
        let body: JSONValue = ["algorithm": "m.megolm_backup.v1.curve25519-aes-sha2", "auth_data": ["public_key": .string(key.publicKey.base64)]]
        let response = try await server.request(RawAdminRequest(method: .post, path: path, body: body), as: account)
            .requiring(status: 200..<300, path: path)
        return try response.document().root.decode(String.self, at: "version")
    }

    /// The server's current version for `account` and the number of keys it holds.
    func serverVersion(of account: TestAccount) async throws -> ServerBackup {
        let path = "/_matrix/client/v3/room_keys/version"
        let response = try await server.request(RawAdminRequest(method: .get, path: path, body: nil), as: account)
            .requiring(status: 200..<300, path: path)
        let root = try response.document().root
        return ServerBackup(version: try root.decode(String.self, at: "version"), count: try root.decode(Int64.self, at: "count"))
    }

    /// Has the device read the current version and settles the read.
    func readVersion() async throws {
        let reads = BackupVersionReads(creator: device.creator)
        try await device.store.write { txn throws(StoreFailure) in try reads.request(in: &txn) }
        try await device.settle()
    }

    /// Hands the device `key` as an entered recovery input would.
    func adopt(_ key: BackupPrivateKey) async throws -> BackupKeyAdoption {
        let own = device.own
        return try await device.store.write { txn throws(StoreFailure) in try BackupKeys.adopt(key, source: .userEntry, own: own, in: &txn) }
    }
}

/// The server's current backup.
struct ServerBackup: Sendable, Equatable {
    /// Its version.
    let version: String
    /// The keys it holds.
    let count: Int64
}
