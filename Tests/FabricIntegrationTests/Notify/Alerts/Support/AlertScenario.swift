import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricTestHarness
import Foundation

/// tuwunel and one Fabric device of alice with the ledger's alert sources (`AlertDevice`), talking to the server
/// directly; the verification driver is another device of alice.
struct AlertScenario: Sendable {
    /// The server.
    let instance: TuwunelInstance
    /// Fabric's user.
    let alice: TestAccount
    /// Fabric's device.
    let device: AlertDevice

    /// Runs `body` against a fresh server, coordinator and device, and tears everything down; the body is one
    /// scenario, so the device's store is audited when it ends (BB-A9, `ScenarioAudit`).
    static func with<Result: Sendable>(_ body: @Sendable (AlertScenario) async throws -> Result) async throws -> Result {
        try await ScenarioAudit.scope {
            try await run(body)
        }
    }

    /// Starts the server, coordinator and device, runs `body` and tears everything down.
    private static func run<Result: Sendable>(_ body: @Sendable (AlertScenario) async throws -> Result) async throws -> Result {
        let instance = try await TuwunelInstance.start(InstanceVariant(suite: "pn-alerts"))
        let alice: TestAccount
        do {
            alice = try await instance.registerUser(prefix: "alice")
        } catch {
            await instance.stop(retaining: .keep)
            throw error
        }
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: try HomeserverURL(validating: instance.baseURL.absoluteString)),
                credentials: StaticToken(token: AccessToken(alice.accessToken)), transport: URLSessionTransport(appVersion: "test"), time: .system,
                spill: .memoryOnly))
        let (observations, network) = AsyncStream.makeStream(of: NetworkObservation.self)
        let result: Swift.Result<Result, any Error> = await withTaskGroup(of: Void.self) { group in
            group.addTask { await coordinator.follow(observations) }
            let result: Swift.Result<Result, any Error>
            do {
                let device = try await AlertDevice.create(user: alice.userID, device: alice.deviceID, account: account, sender: coordinator)
                try await device.sync()
                result = .success(try await body(AlertScenario(instance: instance, alice: alice, device: device)))
            } catch {
                result = .failure(error)
            }
            network.finish()
            await group.waitForAll()
            return result
        }
        switch result {
        case .success: await instance.stop()
        case .failure: await instance.stop(retaining: .keep)
        }
        return try result.get()
    }

    /// Starts the verification driver (a nio peer with the EI extensions) as a second device of alice.
    func driverOnAnotherDevice() async throws -> VerifyDriver {
        let response = try await instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(alice.userID.rawValue)],
                    "password": .string(alice.password),
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login")
        let root = try response.document().root
        let other = TestAccount(
            userID: alice.userID, deviceID: try root.decode(DeviceId.self, at: "device_id"), accessToken: try root.decode(String.self, at: "access_token"),
            password: alice.password)
        let extensions = HarnessEnvironment.current.peersDirectory.appending(path: "EI", directoryHint: .isDirectory)
        let nio = try await NioPeer.start(account: other, homeserver: instance.baseURL, extensions: [extensions])
        try await nio.syncOnce()
        _ = try await nio.peer.send("ext_ei_verify_drain")
        return VerifyDriver(nio: nio)
    }
}
