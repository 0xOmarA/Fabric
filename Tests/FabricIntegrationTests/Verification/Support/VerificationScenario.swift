import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricStore
import FabricTestHarness
import FabricTestTime
import Foundation

/// tuwunel and one Fabric device of alice with trust and verification, talking to the server through a request
/// coordinator on the device's manual clock, so no deadline or backoff of Fabric's runs on real time; the nio peers talk
/// to tuwunel directly. Only the interop test with nio's own SAS uses it: every other verification test runs on the
/// in-memory relay (`RelayScenario`).
struct VerificationScenario: Sendable {
    /// The server.
    let instance: TuwunelInstance
    /// Fabric's user.
    let alice: TestAccount
    /// Fabric's device.
    let device: VerificationDevice

    /// Runs `body` against a fresh server, coordinator and device, and tears everything down.
    static func with<Result: Sendable>(_ body: @Sendable (VerificationScenario) async throws -> Result) async throws -> Result {
        let instance = try await TuwunelInstance.start(InstanceVariant(suite: "e2ee-verification"))
        let alice: TestAccount
        do {
            alice = try await instance.registerUser(prefix: "alice")
        } catch {
            await instance.stop(retaining: .keep)
            throw error
        }
        let time = ManualTimeSource()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: try HomeserverURL(validating: instance.baseURL.absoluteString)),
                credentials: StaticToken(token: AccessToken(alice.accessToken)), transport: URLSessionTransport(appVersion: "test"),
                time: time.timeSource, spill: .memoryOnly))
        let result: Swift.Result<Result, any Error>
        do {
            let device = try await VerificationDevice.create(user: alice.userID, device: alice.deviceID, account: account, sender: coordinator, time: time)
            do {
                try await device.sync()
                result = .success(try await body(VerificationScenario(instance: instance, alice: alice, device: device)))
            } catch {
                result = .failure(error)
            }
            await device.stop()
        } catch {
            result = .failure(error)
        }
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

    /// Starts a verification driver (a nio peer with the EI extensions) as `account`, with its device keys uploaded.
    func driver(_ account: TestAccount) async throws -> VerifyDriver {
        let extensions = HarnessEnvironment.current.peersDirectory.appending(path: "EI", directoryHint: .isDirectory)
        let nio = try await NioPeer.start(account: account, homeserver: instance.baseURL, extensions: [extensions])
        try await nio.syncOnce()
        _ = try await nio.peer.send("ext_ei_verify_drain")
        return VerifyDriver(nio: nio)
    }
}
