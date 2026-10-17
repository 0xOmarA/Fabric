import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricNet
import FabricStore
import FabricTestHarness
import Foundation

/// tuwunel with the fault proxy in front of it, one Fabric device of alice with the identity operations, and
/// alice's second device as the identity driver; Fabric's requests go through the proxy and an
/// `InterleavingSender`, the driver and the checker talk to tuwunel directly.
struct IdentityScenario: Sendable {
    /// The server.
    let instance: TuwunelInstance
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

    /// Runs `body` against a fresh server, proxy, coordinator, device, driver and checker, and tears everything
    /// down; the device awaits a concurrent backup winner's key with `winnerKeyWait`.
    static func with<Result: Sendable>(
        winnerKeyWait: WinnerKeyWait = .standard, _ body: @Sendable (IdentityScenario) async throws -> Result
    ) async throws -> Result {
        let instance = try await TuwunelInstance.start(InstanceVariant(suite: "e2ee-identity"))
        let proxy: FaultProxy
        let alice: TestAccount
        let other: TestAccount
        do {
            proxy = try await FaultProxy.start(upstream: instance.baseURL)
            alice = try await instance.registerUser(prefix: "alice")
            other = try await Self.login(alice, on: instance)
        } catch {
            await instance.stop(retaining: .keep)
            throw error
        }
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: homeserver), credentials: StaticToken(token: AccessToken(alice.accessToken)),
                transport: URLSessionTransport(appVersion: "test"), time: .system, spill: .memoryOnly))
        let (observations, network) = AsyncStream.makeStream(of: NetworkObservation.self)
        let result: Swift.Result<Result, any Error> = await withTaskGroup(of: Void.self) { group in
            group.addTask { await coordinator.follow(observations) }
            let result: Swift.Result<Result, any Error>
            do {
                let sender = InterleavingSender(upstream: coordinator)
                let device = try await IdentityDevice.create(
                    user: alice.userID, device: alice.deviceID, account: account, sender: sender, winnerKeyWait: winnerKeyWait)
                result = .success(
                    try await IdentityPeer.with(.driver, account: other, baseURL: instance.baseURL) { driver in
                        try await IdentityPeer.with(.checker, account: alice, baseURL: instance.baseURL) { checker in
                            try await body(
                                IdentityScenario(instance: instance, proxy: proxy, alice: alice, device: device, driver: driver, checker: checker))
                        }
                    })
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

    /// Mirrors account data, the backup version and the own keys into Fabric's store and returns the verdict.
    func verdict() async throws -> CryptoConfigurationVerdict {
        try await device.mirrorOwnKeys(from: instance, as: alice)
        try await device.mirrorAccountData(from: instance, as: alice)
        try await device.mirrorBackupVersion(from: instance, as: alice)
        return try await device.verdict()
    }

    /// The unlocked default key of `recoveryKey` against the mirrored account data.
    func unlock(_ recoveryKey: RecoveryKeyText) async throws -> UnlockedSecretStorageKey {
        try await device.mirrorAccountData(from: instance, as: alice)
        let contents = try await device.store.read { txn throws(StoreFailure) in try SecretStorageReading.contents(in: txn) }
        return try RecoveryValidator.unlock(.recoveryKey(recoveryKey), against: contents).get()
    }

    /// The account data `type` as the server holds it.
    func accountData(_ type: String) async throws -> JSONObject? {
        try await IdentityDevice.accountData(type, from: instance, as: alice)
    }

    /// Logs `account`'s user in once more, creating another device of the same user.
    private static func login(_ account: TestAccount, on instance: TuwunelInstance) async throws -> TestAccount {
        let response = try await instance.request(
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
