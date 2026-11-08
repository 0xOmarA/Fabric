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

/// A tenant of the test process's shared tuwunel (`ScenarioServer`) with the scenario's proxy listener in front of
/// it, one Fabric device of alice with the identity operations, and alice's second device as the identity driver;
/// Fabric's requests go through the listener and an `InterleavingSender`, the driver and the checker talk to tuwunel
/// directly. The coordinator and the device share one manual clock (`time`): a backoff or a bounded wait passes only
/// when the device's driver advances it.
struct IdentityScenario: Sendable {
    /// The server.
    let server: ScenarioServer
    /// The proxy in front of it for Fabric's requests.
    let proxy: FaultProxy
    /// Fabric's user and device.
    let alice: TestAccount
    /// Fabric's device.
    let device: IdentityDevice
    /// Alice's other device, driven by `identity_driver.py`.
    let driver: IdentityPeer
    /// The independent checker.
    let checker: IdentityPeer

    /// The clocks of the coordinator and the device, which only the device's driver moves.
    var time: ManualTimeSource {
        device.time
    }

    /// Runs `body` against a tenant of the shared server, a proxy listener, a coordinator, a device, a driver and a
    /// checker, and tears everything down; the device awaits a concurrent backup winner's key with `winnerKeyWait`.
    static func with<Result: Sendable>(
        winnerKeyWait: WinnerKeyWait = .standard, _ body: @Sendable (IdentityScenario) async throws -> Result
    ) async throws -> Result {
        try await ScenarioServer.with(.standard) { server, proxy in
            let alice = try await server.registerUser(prefix: "alice")
            let other = try await Self.login(alice, on: server)
            let account = try AccountKey("0123456789abcdef0123456789abcdef")
            let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
            let time = ManualTimeSource()
            let coordinator = RequestCoordinator(
                configuration: CoordinatorConfiguration(
                    accounts: SingleAccount(account: account, homeserver: homeserver), credentials: StaticToken(token: AccessToken(alice.accessToken)),
                    transport: URLSessionTransport(appVersion: "test"), time: time.timeSource, spill: .memoryOnly))
            let sender = InterleavingSender(upstream: coordinator)
            let device = try await IdentityDevice.create(
                user: alice.userID, device: alice.deviceID, account: account, sender: sender, winnerKeyWait: winnerKeyWait, time: time)
            return try await IdentityPeer.with(.driver, account: other, baseURL: server.serverURL) { driver in
                try await IdentityPeer.with(.checker, account: alice, baseURL: server.serverURL) { checker in
                    try await body(IdentityScenario(server: server, proxy: proxy, alice: alice, device: device, driver: driver, checker: checker))
                }
            }
        }
    }

    /// Mirrors account data, the backup version and the own keys into Fabric's store and returns the verdict.
    func verdict() async throws -> CryptoConfigurationVerdict {
        try await device.mirrorOwnKeys(from: server, as: alice)
        try await device.mirrorAccountData(from: server, as: alice)
        try await device.mirrorBackupVersion(from: server, as: alice)
        return try await device.verdict()
    }

    /// The unlocked default key of `recoveryKey` against the mirrored account data.
    func unlock(_ recoveryKey: RecoveryKeyText) async throws -> UnlockedSecretStorageKey {
        try await device.mirrorAccountData(from: server, as: alice)
        let contents = try await device.store.read { txn throws(StoreFailure) in try SecretStorageReading.contents(in: txn) }
        return try RecoveryValidator.unlock(.recoveryKey(recoveryKey), against: contents).get()
    }

    /// The account data `type` as the server holds it.
    func accountData(_ type: String) async throws -> JSONObject? {
        try await IdentityDevice.accountData(type, from: server, as: alice)
    }

    /// Logs `account`'s user in once more, creating another device of the same user.
    private static func login(_ account: TestAccount, on server: ScenarioServer) async throws -> TestAccount {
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
            userID: account.userID, deviceID: try root.decode(DeviceId.self, at: "device_id"), accessToken: try root.decode(String.self, at: "access_token"),
            password: account.password)
    }
}

/// The recovery key text of an unpadded Base64 secret-storage key, as the driver reports keys.
enum DriverKeys {
    /// The key's recovery key text.
    static func recoveryKey(ofBase64 key: String) throws -> RecoveryKeyText {
        let padded = key + String(repeating: "=", count: (4 - key.count % 4) % 4)
        guard let bytes = Data(base64Encoded: padded) else {
            throw DriverKeyError.notBase64
        }
        return RecoveryKeyCodec.encode(SecretBytes(Array(bytes)))
    }
}

/// Why a driver key could not be read.
enum DriverKeyError: Error {
    /// The text is not Base64.
    case notBase64
}
