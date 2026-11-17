import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricTestHarness
import FabricTestTime
import Foundation
import Synchronization

/// A tenant of the test process's shared tuwunel (`ScenarioServer`) with the scenario's proxy listener in front of
/// it, and one Fabric device of alice with the encryption service, DC's room state and the E2EE core; alice's requests
/// go through the listener and a `GatedSender`, peers (nio, other users' raw requests) talk to tuwunel directly.
///
/// Every deadline, backoff and bounded wait of Fabric's runs on the scenario's manual clocks (`time`): the coordinator,
/// the intent engine, the share waits and the homeserver clock. The listener's delays and long polls run on its
/// virtual clock (docs/TESTING.md 2, Servers). Nothing moves either but the test, so a retry, a bound or a proxy
/// delay happens exactly when the test advances to it, however fast the machine runs.
struct EncryptionScenario: Sendable {
    /// The server.
    let server: ScenarioServer
    /// The proxy in front of it for Fabric's requests.
    let proxy: FaultProxy
    /// Fabric's user.
    let alice: TestAccount
    /// The coordinator every Fabric request goes through, whose exchanges on the wire `settle()` compares with the proxy.
    let coordinator: RequestCoordinator
    /// The sender of every Fabric request.
    let sender: GatedSender
    /// Fabric's device.
    let device: EncryptionDevice
    /// The clocks of every Fabric component of the scenario.
    var time: ManualTimeSource { device.time }

    /// Runs `body` against a tenant of the shared server, a proxy listener, a coordinator and a device, and tears
    /// everything down; the device's keys are published before `body` or left to the engine `body` runs, as `keys`
    /// says.
    static func with<Result: Sendable>(
        policy: any SharingPolicySource = FixedSharingPolicy(.crossSignedOrIdentityless), keys: KeyPublication = .beforeTest,
        _ body: @Sendable (EncryptionScenario) async throws -> Result
    ) async throws -> Result {
        try await ScenarioServer.with(.standard, proxyClock: .virtual) { server, proxy in
            let alice = try await server.registerUser(prefix: "alice")
            let account = try AccountKey("0123456789abcdef0123456789abcdef")
            let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
            let time = ManualTimeSource()
            let coordinator = RequestCoordinator(
                configuration: CoordinatorConfiguration(
                    accounts: SingleAccount(account: account, homeserver: homeserver),
                    credentials: StaticToken(token: AccessToken(alice.accessToken)),
                    transport: URLSessionTransport(appVersion: "test"), time: time.timeSource, spill: .memoryOnly))
            let sender = GatedSender(upstream: coordinator)
            let device = try await EncryptionDevice.create(
                user: alice.userID, device: alice.deviceID, account: account, sender: sender, policy: policy, time: time)
            if case .beforeTest = keys {
                try await device.settle()
            }
            return try await body(
                EncryptionScenario(server: server, proxy: proxy, alice: alice, coordinator: coordinator, sender: sender, device: device))
        }
    }

    /// Returns once Fabric and its server are still together (docs/TESTING.md 2, Processes): every task on the
    /// scenario's clocks has reached a wait or finished, and the exchanges the coordinator has on the wire are exactly
    /// the requests the proxy holds parked (a hold, a black hole) for a client still connected, with the proxy's reading
    /// unchanged across the round. A request on its way to the proxy counts at the coordinator only, an answer on its
    /// way back counts there still; either ends without any clock moving. A round whose two proxy readings agree but
    /// whose sides do not waits for the next change on either side (the proxy's `awaitChange`, the coordinator's
    /// `exchangeChange`) before it reads both again, so a request in transit costs one more round, not a loop that
    /// asks the proxy as fast as it answers. Nothing then happens until the test acts or advances `time`.
    func settle() async throws {
        while true {
            settleRounds.count()
            let before = try await proxy.awaitParked(.everyOpenRequest)
            await time.settle()
            let generation = coordinator.exchangeChanges
            let exchanges = coordinator.exchangesInFlight
            let (after, mark) = try await proxy.pendingMarked()
            if after == before, after.parked == after.inFlight, exchanges == after.inFlight - after.abandoned {
                return
            }
            if after == before {
                try await Self.firstChange(at: proxy, since: mark, or: coordinator, since: generation)
            }
        }
    }

    /// Returns once the proxy changed after `mark` or the coordinator's exchanges changed after `generation`,
    /// whichever comes first.
    private static func firstChange(
        at proxy: FaultProxy, since mark: ProxyChangeMark, or coordinator: RequestCoordinator, since generation: Int
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { _ = try await proxy.awaitChange(since: mark) }
            group.addTask { await coordinator.exchangeChange(since: generation) }
            _ = try await group.next()
            group.cancelAll()
        }
    }

    /// The rounds every `settle()` of this scenario took, so a test can bound them.
    let settleRounds = SettleRounds()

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

/// A count of `EncryptionScenario.settle()` rounds.
final class SettleRounds: Sendable {
    /// The rounds so far.
    private let rounds = Mutex(0)

    /// Counts one round.
    func count() {
        rounds.withLock { $0 += 1 }
    }

    /// The rounds so far.
    var total: Int {
        rounds.withLock { $0 }
    }
}
