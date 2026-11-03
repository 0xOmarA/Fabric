import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricTestHarness
import Foundation

/// A tenant of the test process's shared tuwunel (`ScenarioServer`) with the scenario's proxy listener in front of
/// it, and one Fabric device of alice with the encryption service, DC's room state and the E2EE core; alice's requests
/// go through the listener and a `GatedSender`, peers (nio, other users' raw requests) talk to tuwunel directly.
struct EncryptionScenario: Sendable {
    /// The server.
    let server: ScenarioServer
    /// The proxy in front of it for Fabric's requests.
    let proxy: FaultProxy
    /// Fabric's user.
    let alice: TestAccount
    /// The sender of every Fabric request.
    let sender: GatedSender
    /// Fabric's device.
    let device: EncryptionDevice

    /// Runs `body` against a tenant of the shared server, a proxy listener, a coordinator and a device, and tears
    /// everything down; the device's keys are published before `body` or left to the engine `body` runs, as `keys`
    /// says.
    static func with<Result: Sendable>(
        policy: any SharingPolicySource = FixedSharingPolicy(.crossSignedOrIdentityless), keys: KeyPublication = .beforeTest,
        _ body: @Sendable (EncryptionScenario) async throws -> Result
    ) async throws -> Result {
        try await ScenarioServer.with(.standard) { server, proxy in
            let alice = try await server.registerUser(prefix: "alice")
            let account = try AccountKey("0123456789abcdef0123456789abcdef")
            let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
            let coordinator = RequestCoordinator(
                configuration: CoordinatorConfiguration(
                    accounts: SingleAccount(account: account, homeserver: homeserver),
                    credentials: StaticToken(token: AccessToken(alice.accessToken)),
                    transport: URLSessionTransport(appVersion: "test"), time: .system, spill: .memoryOnly))
            let sender = GatedSender(upstream: coordinator)
            let device = try await EncryptionDevice.create(
                user: alice.userID, device: alice.deviceID, account: account, sender: sender, policy: policy)
            if case .beforeTest = keys {
                try await device.settle()
            }
            return try await body(EncryptionScenario(server: server, proxy: proxy, alice: alice, sender: sender, device: device))
        }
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

    /// A room `peer` creates with encryption, inviting alice and `others`; alice joins, Fabric and the peer sync.
    func encryptedRoom(createdBy peer: NioPeer, inviting others: [UserId] = []) async throws -> RoomId {
        let room = try await peer.createRoom(name: "encrypted", encryption: .encrypted, invite: [alice.userID] + others)
        try await joinAsAlice(room)
        try await device.sync()
        try await peer.syncOnce()
        return room
    }

    /// Logs `account`'s user in again: a second device of the same user.
    func secondDevice(of account: TestAccount) async throws -> TestAccount {
        let login = try await server.request(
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

    /// Joins `room` as alice directly on the server.
    func joinAsAlice(_ room: RoomId) async throws {
        _ = try await server.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: .object(JSONObject())), as: alice
        ).requiring(status: 200..<300, path: "join")
    }

    /// Sends a raw request as `account` straight to tuwunel and returns the response body.
    @discardableResult
    func raw(_ method: FabricTestHarness.HTTPMethod, _ path: String, body: JSONValue? = nil, as account: TestAccount) async throws -> JSONValue {
        let response = try await server.request(RawAdminRequest(method: method, path: path, body: body), as: account)
            .requiring(status: 200..<300, path: path)
        return try response.document().root.value()
    }

    /// The proxy's log of alice's `PUT` requests whose path contains `fragment`, in order.
    func puts(containing fragment: String) async throws -> [ProxyLogEntry] {
        try await proxy.log().filter { $0.method == "PUT" && $0.path.contains(fragment) }
    }
}

/// When a scenario's device publishes its keys.
enum KeyPublication: Sendable {
    /// Before the test body runs.
    case beforeTest
    /// While the test body runs its engine, as right after a login.
    case duringTest
}
