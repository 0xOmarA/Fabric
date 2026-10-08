import FabricAPI
import FabricCore
import FabricCrypto
import FabricJSON
import FabricNet
import FabricTestHarness
import Foundation

/// tuwunel with the fault proxy in front of it, and one Fabric device of alice whose requests go through the
/// proxy and a `HoldingSender`; peers (nio, other users' raw requests) talk to tuwunel directly.
struct E2EEScenario: Sendable {
    /// The server.
    let instance: TuwunelInstance
    /// The proxy in front of it for Fabric's requests.
    let proxy: FaultProxy
    /// Fabric's user.
    let alice: TestAccount
    /// The sender of every Fabric request.
    let sender: HoldingSender
    /// Fabric's device.
    let device: E2EEDevice

    /// Runs `body` against a fresh server, proxy, coordinator and device, and tears everything down.
    static func with<Result: Sendable>(_ body: @Sendable (E2EEScenario) async throws -> Result) async throws -> Result {
        let instance = try await TuwunelInstance.start(InstanceVariant(suite: "e2ee-core"))
        let proxy: FaultProxy
        let alice: TestAccount
        do {
            proxy = try await FaultProxy.start(upstream: instance.baseURL)
            alice = try await instance.registerUser(prefix: "alice")
        } catch {
            await instance.stop(retaining: .keep)
            throw error
        }
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: homeserver),
                credentials: StaticToken(token: AccessToken(alice.accessToken)),
                transport: URLSessionTransport(appVersion: "test"), time: .system, spill: .memoryOnly))
        let (observations, network) = AsyncStream.makeStream(of: NetworkObservation.self)
        let result: Swift.Result<Result, any Error> = await withTaskGroup(of: Void.self) { group in
            group.addTask { await coordinator.follow(observations) }
            let result: Swift.Result<Result, any Error>
            do {
                let sender = HoldingSender(upstream: coordinator)
                let device = try await E2EEDevice.create(user: alice.userID, device: alice.deviceID, account: account, sender: sender)
                let scenario = E2EEScenario(instance: instance, proxy: proxy, alice: alice, sender: sender, device: device)
                result = .success(try await body(scenario))
            } catch {
                result = .failure(error)
            }
            network.finish()
            await group.waitForAll()
            return result
        }
        await proxy.stop()
        switch result {
        case .success: await instance.stop()
        case .failure: await instance.stop(retaining: .keep)
        }
        return try result.get()
    }

    /// Registers another user.
    func register(_ prefix: String) async throws -> TestAccount {
        try await instance.registerUser(prefix: prefix)
    }

    /// Starts a nio peer as `account` with the EI peer extensions.
    func nio(_ account: TestAccount) async throws -> NioPeer {
        let extensions = HarnessEnvironment.current.peersDirectory.appending(path: "EI", directoryHint: .isDirectory)
        return try await NioPeer.start(account: account, homeserver: instance.baseURL, extensions: [extensions])
    }

    /// Logs alice in again straight on tuwunel: a second device of Fabric's user, without keys until a peer
    /// started with it uploads them.
    func secondDevice() async throws -> TestAccount {
        let login = try await instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(alice.userID.rawValue)],
                    "password": .string(alice.password),
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login").document().root
        return TestAccount(
            userID: alice.userID, deviceID: try login.decode(DeviceId.self, at: "device_id"),
            accessToken: try login.decode(String.self, at: "access_token"), password: alice.password)
    }

    /// The Ed25519 key tuwunel publishes for `account`'s device, read with a `/keys/query` of its own.
    func publishedSigningKey(of account: TestAccount) async throws -> Ed25519PublicKey {
        let user = JSONKey(account.userID.rawValue)
        let device = JSONKey(account.deviceID.rawValue)
        let root = try await instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/keys/query", body: ["device_keys": [user: .array([])]]),
            as: account
        ).requiring(status: 200..<300, path: "keys/query").document().root
        guard let keys = try root.member("device_keys")[user]?[device]?.member("keys") else {
            throw E2EEScenarioError.deviceNotPublished(account.deviceID)
        }
        return try Ed25519PublicKey(base64: try keys.decode(String.self, at: JSONKey("ed25519:" + account.deviceID.rawValue)))
    }

    /// Joins `room` as alice directly on the server.
    func joinAsAlice(_ room: RoomId) async throws {
        _ = try await instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: .object(JSONObject())), as: alice
        ).requiring(status: 200..<300, path: "join")
    }

    /// Claims one `signed_curve25519` key of alice's device as `account` and returns the key object's ID and
    /// whether it is a fallback key.
    func claimAliceKey(as account: TestAccount) async throws -> ClaimedByPeer {
        let response = try await instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/keys/claim",
                body: ["one_time_keys": [JSONKey(alice.userID.rawValue): [JSONKey(alice.deviceID.rawValue): "signed_curve25519"]]]),
            as: account
        ).requiring(status: 200..<300, path: "keys/claim")
        let keys = try response.document().root.member("one_time_keys")[JSONKey(alice.userID.rawValue)]?[JSONKey(alice.deviceID.rawValue)]
        guard let entry = try keys?.members().first else {
            return .none
        }
        return .key(
            id: entry.key.rawValue, publicKey: try entry.value.decode(String.self, at: "key"),
            fallback: (try entry.value.decodeIfPresent(Bool.self, at: "fallback")) ?? false)
    }

    /// Sends one to-device event of `type` with `content` from `account` to alice's device.
    func sendToAlice(from account: TestAccount, type: String, content: JSONValue) async throws {
        _ = try await instance.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/sendToDevice/\(type)/\(UUID().uuidString)",
                body: ["messages": [JSONKey(alice.userID.rawValue): [JSONKey(alice.deviceID.rawValue): content]]]),
            as: account
        ).requiring(status: 200..<300, path: "sendToDevice")
    }
}

/// What a peer's claim of one of alice's keys returned.
enum ClaimedByPeer: Sendable, Equatable {
    /// A key.
    case key(id: String, publicKey: String, fallback: Bool)
    /// No key was available.
    case none
}

/// Why a scenario helper stopped.
enum E2EEScenarioError: Error {
    /// tuwunel lists no keys for the device.
    case deviceNotPublished(DeviceId)
}
