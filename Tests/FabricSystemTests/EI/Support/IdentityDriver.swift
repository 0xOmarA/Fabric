import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// Another client of Fabric's user (`Tests/Peers/EI/identity_driver.py`, EI 4.1): it writes identities and secret
/// storage with its own device's token from the spec text, so a concurrent reset elsewhere is made by code that shares
/// nothing with Fabric.
struct IdentityDriver: Sendable {
    /// The JSON-line connection.
    let peer: JSONLinePeer

    /// Runs `body` with a driver logged in as `device` (another device of the user) on `scenario`'s server, stopping
    /// it afterwards, also when `body` throws.
    static func with<Result: Sendable>(_ device: TestAccount, in scenario: SystemScenario, _ body: (IdentityDriver) async throws -> Result)
        async throws -> Result
    {
        let environment = HarnessEnvironment.current
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "identity-driver")
        let script = environment.peersDirectory.appending(path: "EI/identity_driver.py", directoryHint: .notDirectory)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "identity-driver", executable: environment.python, arguments: [script.path(percentEncoded: false)],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": directory.path(percentEncoded: false)],
                logFile: directory.appending(path: "identity-driver.log", directoryHint: .notDirectory), input: .commands, output: .lines))
        let driver = IdentityDriver(peer: JSONLinePeer(process: process))
        do {
            _ = try await driver.peer.send(
                "configure",
                [
                    "base_url": .string(scenario.instance.baseURL.absoluteString), "user_id": .string(device.userID.rawValue),
                    "access_token": .string(device.accessToken), "password": .string(device.password),
                ])
            let result = try await body(driver)
            await driver.peer.stop()
            return result
        } catch {
            await driver.peer.stop()
            throw error
        }
    }

    /// A whole reset by this client: a new identity (password UIA), a new secret-storage key described, the three
    /// cross-signing secrets added to the current documents under it (existing entries kept), then the default
    /// switched to it.
    func fullReset() async throws -> DriverReset {
        let result = try await peer.send("full_reset", ["mode": "merge"], timeout: .seconds(120))
        let storage = try result.member("storage")
        return DriverReset(
            master: try result.member("identity").member("public").decode(String.self, at: "master"), keyId: try storage.decode(String.self, at: "key_id"),
            key: try storage.decode(String.self, at: "key"))
    }
}

/// The identity and secret-storage key another client's reset left.
struct DriverReset: Sendable, Equatable {
    /// The new master key's public key, unpadded Base64.
    let master: String
    /// The new secret-storage key's ID, now the default.
    let keyId: String
    /// The new secret-storage key, unpadded Base64.
    let key: String
}

extension SystemScenario {
    /// `m.secret_storage.default_key`'s key ID as the server holds it for `user`, read at tuwunel directly.
    func defaultSecretStorageKey(of user: TestAccount) async throws -> String {
        try await instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/user/\(user.userID.rawValue)/account_data/m.secret_storage.default_key"), as: user
        ).requiring(status: 200..<300, path: "account_data").document().root.decode(String.self, at: "key")
    }
}
