import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricTestHarness
import Foundation

/// tuwunel with Fabric devices of several accounts, each with its own coordinator, for history sharing between
/// users; nio peers talk to tuwunel directly.
struct HistoryScenario: Sendable {
    /// The server.
    let instance: TuwunelInstance
    /// The observation streams of the coordinators, finished at teardown.
    private let network: NetworkFeeds

    /// Runs `body` against a fresh server and tears everything down, coordinators included.
    static func with<Result: Sendable>(_ body: @Sendable (HistoryScenario) async throws -> Result) async throws -> Result {
        let instance = try await TuwunelInstance.start(InstanceVariant(suite: "e2ee-history"))
        let feeds = NetworkFeeds()
        let result: Swift.Result<Result, any Error>
        do {
            result = .success(try await body(HistoryScenario(instance: instance, network: feeds)))
        } catch {
            result = .failure(error)
        }
        await feeds.finish()
        switch result {
        case .success: await instance.stop()
        case .failure: await instance.stop(retaining: .keep)
        }
        return try result.get()
    }

    /// Registers a user.
    func register(_ prefix: String) async throws -> TestAccount {
        try await instance.registerUser(prefix: prefix)
    }

    /// Logs `account`'s user in again: another device of the same user.
    func secondDevice(of account: TestAccount) async throws -> TestAccount {
        let login = try await instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(account.userID.rawValue)],
                    "password": .string(account.password),
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login").document().root
        return TestAccount(
            userID: account.userID, deviceID: try login.decode(DeviceId.self, at: "device_id"),
            accessToken: try login.decode(String.self, at: "access_token"), password: account.password)
    }

    /// A Fabric device of `account` talking to tuwunel through a coordinator of its own, with its keys published.
    func device(for account: TestAccount, key: String, facts: SharedHistoryFacts = SharedHistoryFacts()) async throws -> BackupDevice {
        let accountKey = try AccountKey(key)
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: accountKey, homeserver: try HomeserverURL(validating: instance.baseURL.absoluteString)),
                credentials: StaticToken(token: AccessToken(account.accessToken)), transport: URLSessionTransport(appVersion: "test"),
                time: .system, spill: .memoryOnly))
        await network.follow(coordinator)
        let device = try await BackupDevice.create(user: account.userID, device: account.deviceID, account: accountKey, sender: coordinator, facts: facts)
        try await device.settle()
        return device
    }

    /// Starts a nio peer as `account` with the EI peer extensions.
    func nio(_ account: TestAccount) async throws -> NioPeer {
        let extensions = HarnessEnvironment.current.peersDirectory.appending(path: "EI", directoryHint: .isDirectory)
        return try await NioPeer.start(account: account, homeserver: instance.baseURL, extensions: [extensions])
    }
}

/// The network observation feeds of the scenario's coordinators and the tasks following them.
private actor NetworkFeeds {
    /// The continuation of each coordinator's feed.
    private var feeds: [AsyncStream<NetworkObservation>.Continuation] = []
    /// The tasks following them.
    private var tasks: [Task<Void, Never>] = []

    /// Starts `coordinator` following a feed of its own.
    func follow(_ coordinator: RequestCoordinator) {
        let (observations, feed) = AsyncStream.makeStream(of: NetworkObservation.self)
        feeds.append(feed)
        tasks.append(Task { await coordinator.follow(observations) })
    }

    /// Finishes every feed and waits for the followers.
    func finish() async {
        feeds.forEach { $0.finish() }
        for task in tasks {
            await task.value
        }
    }
}
