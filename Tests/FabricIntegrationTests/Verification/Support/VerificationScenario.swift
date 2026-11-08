import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricStore
import FabricTestHarness
import FabricTestTime
import Foundation

/// A tenant of the test process's shared tuwunel (`ScenarioServer`) and one Fabric device of alice with trust and
/// verification, talking to the server through the scenario's proxy listener and a request coordinator on the device's
/// manual clock, so no deadline or backoff of Fabric's runs on real time; the nio peers talk to tuwunel directly. Only
/// the tests whose subject is the server or nio use it (nio's own SAS, Olm secret delivery and tuwunel's acceptance of
/// Fabric's signature): every other verification test runs on the in-memory relay (`RelayScenario`).
struct VerificationScenario: Sendable {
    /// The server.
    let server: ScenarioServer
    /// Fabric's user.
    let alice: TestAccount
    /// Fabric's device.
    let device: VerificationDevice

    /// Runs `body` against a tenant of the shared server, a proxy listener, a coordinator and a device, and tears
    /// everything down.
    static func with<Result: Sendable>(_ body: @Sendable (VerificationScenario) async throws -> Result) async throws -> Result {
        try await ScenarioServer.with(.standard) { server, proxy in
            let alice = try await server.registerUser(prefix: "alice")
            let time = ManualTimeSource()
            let account = try AccountKey("0123456789abcdef0123456789abcdef")
            let coordinator = RequestCoordinator(
                configuration: CoordinatorConfiguration(
                    accounts: SingleAccount(account: account, homeserver: try HomeserverURL(validating: proxy.url.absoluteString)),
                    credentials: StaticToken(token: AccessToken(alice.accessToken)), transport: URLSessionTransport(appVersion: "test"),
                    time: time.timeSource, spill: .memoryOnly))
            let device = try await VerificationDevice.create(
                user: alice.userID, device: alice.deviceID, account: account, sender: coordinator, time: time, server: .remote)
            let result: Swift.Result<Result, any Error>
            do {
                try await device.sync()
                result = .success(try await body(VerificationScenario(server: server, alice: alice, device: device)))
            } catch {
                result = .failure(error)
            }
            await device.stop()
            return try result.get()
        }
    }

    /// Registers another user.
    func register(_ prefix: String) async throws -> TestAccount {
        try await server.registerUser(prefix: prefix)
    }

    /// Logs `account`'s user in once more, creating another device of the same user.
    func anotherDevice(of account: TestAccount) async throws -> TestAccount {
        let response = try await server.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(account.userID.rawValue)],
                    "password": .string(account.password),
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login")
        let root = try response.document().root
        return TestAccount(
            userID: account.userID, deviceID: try root.decode(DeviceId.self, at: "device_id"),
            accessToken: try root.decode(String.self, at: "access_token"), password: account.password)
    }

    /// The signatures `/keys/query` lists for `device` of `user`, by signing key ID, as the server holds them.
    func serverSignatures(of user: UserId, device: DeviceId) async throws -> [String] {
        let response = try await server.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/keys/query", body: ["device_keys": [JSONKey(user.rawValue): .array([])]]), as: alice
        ).requiring(status: 200..<300, path: "keys/query")
        let object = try response.document().root.member("device_keys")[JSONKey(user.rawValue)]?[JSONKey(device.rawValue)]
        return try object?["signatures"]?[JSONKey(user.rawValue)]?.members().map(\.key.rawValue).sorted() ?? []
    }

    /// Starts a verification driver (a nio peer with the EI extensions) as `account`, with its device keys uploaded.
    func driver(_ account: TestAccount) async throws -> VerifyDriver {
        let extensions = HarnessEnvironment.current.peersDirectory.appending(path: "EI", directoryHint: .isDirectory)
        let nio = try await NioPeer.start(account: account, homeserver: server.serverURL, extensions: [extensions])
        try await nio.syncOnce()
        _ = try await nio.peer.send("ext_ei_verify_drain")
        return VerifyDriver(nio: nio)
    }
}
