import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricProtocol
import FabricTestHarness
import FabricTestTime
import Foundation

/// A second Fabric device of alice in a `GateScenario`: alice signed in again by password, with its own store,
/// Keychain, coordinator and clock, talking to the same proxy. `start` only creates it; `acquireAndRun` is its first
/// acquisition, which confirms its gate and so writes its marker entry.
final class GateSecondDevice: Sendable {
    /// The device.
    let device: GateDevice
    /// Its access token.
    let token: AccessToken
    /// Its coordinator, for requests made as this device outside the owner (its logout).
    let coordinator: RequestCoordinator
    /// The homeserver, the proxy.
    let homeserver: HomeserverURL
    /// Ends the coordinator's network observations.
    private let network: AsyncStream<NetworkObservation>.Continuation
    /// The coordinator's observation task.
    private let following: Task<Void, Never>

    /// The parts of a started device.
    private init(
        device: GateDevice, token: AccessToken, coordinator: RequestCoordinator, homeserver: HomeserverURL,
        network: AsyncStream<NetworkObservation>.Continuation, following: Task<Void, Never>
    ) {
        self.device = device
        self.token = token
        self.coordinator = coordinator
        self.homeserver = homeserver
        self.network = network
        self.following = following
    }

    /// Signs alice in again on `scenario`'s server and creates the device's store; nothing is acquired yet.
    static func start(in scenario: GateScenario) async throws -> GateSecondDevice {
        let alice = scenario.alice
        let localpart = String(alice.userID.rawValue.dropFirst().prefix { $0 != ":" })
        let login = try await scenario.server.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(localpart)],
                    "password": .string(alice.password), "initial_device_display_name": "Second Mac",
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login").document().root
        let deviceID = try login.decode(DeviceId.self, at: "device_id")
        let token = AccessToken(try login.decode(String.self, at: "access_token"))
        let account = try AccountKey("7b7b7b7b7b7b7b7b7b7b7b7b7b7b7b7b")
        let homeserver = try HomeserverURL(validating: scenario.proxy.url.absoluteString)
        let time = ManualTimeSource()
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: homeserver), credentials: StaticToken(token: token),
                transport: URLSessionTransport(appVersion: "test"), time: time.timeSource, spill: .memoryOnly))
        let (observations, network) = AsyncStream.makeStream(of: NetworkObservation.self)
        let following = Task { await coordinator.follow(observations) }
        do {
            let device = try await GateDevice.create(
                own: OwnDevice(user: alice.userID, device: deviceID, account: account), homeserver: homeserver,
                sender: HoldingSender(upstream: coordinator), time: time)
            return GateSecondDevice(
                device: device, token: token, coordinator: coordinator, homeserver: homeserver, network: network, following: following)
        } catch {
            network.finish()
            await following.value
            throw error
        }
    }

    /// Releases the store and stops the coordinator's observations.
    func close() async {
        await device.release()
        network.finish()
        await following.value
    }
}
