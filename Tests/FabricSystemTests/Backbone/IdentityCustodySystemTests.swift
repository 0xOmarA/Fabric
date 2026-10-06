import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The binding of a store to its device identity across `FabricHost` processes (backbone 3.1; EI 1.6, 1.7, 1.9; C9,
/// C13): a store restored behind its Keychain mirror, or a store that is gone, is retired before any outbound
/// crypto, so no old Olm or Megolm state and no old device identity is ever used again.
@Suite(.serialized, .scratchDirectory)
struct IdentityCustodySystemTests {
    /// C13 (system counterpart of W7.4's integration test, real sends): the account directory is copied while no host
    /// runs; an agent then sends 30 encrypted messages and replenishes one-time keys after nio claimed 40 of them, which
    /// advances the custody watermark mirrored into the shared keychain; the copy is restored in the same boot session.
    /// The next agent's custody check finds the store behind the mirror and retires the account: the registry shows it
    /// retired, and the proxy sees no send, no to-device message and no key upload after the restore.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func sameBootDirectoryRestoreIsRetiredBeforeAnyOutboundUseSystem() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("restore", through: agent)
            try await agent.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            try await agent.quit()
            let directory = scenario.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)
            let snapshot = scenario.folder.appending(path: "snapshot-\(account.key.rawValue)", directoryHint: .isDirectory)
            try FileManager.default.copyItem(at: directory, to: snapshot)
            let sender = try await scenario.launch(.agent)
            try await sender.waitForOwning(account.key)
            let uploadsBefore = try await scenario.proxy.log().filter { $0.path == "/_matrix/client/v3/keys/upload" }.count
            for index in 1...30 {
                try await sender.submitText("before the restore \(index)", to: room, account: account.key)
            }
            try await eventually("the 30 messages reach the server", timeout: .seconds(120), interval: .milliseconds(200)) {
                try await scenario.serverMessages(in: room, as: bob.account).filter { event in
                    (try? event.decode(String.self, at: "sender")) == account.user.userID.rawValue
                        && (try? event.decode(String.self, at: "type")) == "m.room.encrypted"
                }.count == 30
            }
            for _ in 1...40 {
                try await scenario.claimOneTimeKey(of: account, as: bob.account)
            }
            try await eventually("the agent replenishes its one-time keys", timeout: .seconds(120), interval: .milliseconds(200)) {
                try await scenario.proxy.log().filter { $0.path == "/_matrix/client/v3/keys/upload" && $0.status == 200 }.count > uploadsBefore
            }
            try await sender.quit()
            try FileManager.default.removeItem(at: directory)
            try FileManager.default.copyItem(at: snapshot, to: directory)
            let mark = try await scenario.logMark()

            // Act
            let restored = try await scenario.launch(.agent)
            let stage = try await eventuallyFinds("the restored account is retired", timeout: .seconds(60), interval: .milliseconds(200)) {
                try await restored.stage(of: account.key).flatMap { $0.hasPrefix("retired") ? $0 : nil }
            }
            let outbound = try await scenario.proxy.log(since: mark).filter { entry in
                entry.path.contains("/send/") || entry.path.contains("/sendToDevice/") || entry.path == "/_matrix/client/v3/keys/upload"
            }

            // Assert
            #expect(stage.contains("retired"))
            #expect(outbound.isEmpty)
            #expect(!restored.ownership(of: account.key).contains { $0.state == "owning" })
        }
    }

    /// C9: the account's directory is deleted while no host runs. The next agent's custody check finds no store and
    /// retires the account without creating one (the agent never creates stores), so the proxy sees no key upload for
    /// the old device; a new sign-in gets a new device ID and publishes that device's keys; once the test removes the
    /// old device at the server through a scripted password UIA, nio's key query no longer lists it.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func deletedStoreNeverReusesDeviceIdentity() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("deleted", through: agent)
            try await agent.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            _ = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            try await agent.quit()
            try FileManager.default.removeItem(
                at: scenario.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory))
            let mark = try await scenario.logMark()

            // Act
            let successor = try await scenario.launch(.agent)
            let stage = try await eventuallyFinds("the account without a store is retired", timeout: .seconds(60), interval: .milliseconds(200)) {
                try await successor.stage(of: account.key).flatMap { $0.hasPrefix("retired") ? $0 : nil }
            }
            let uploadsForOldDevice = try await scenario.proxy.log(since: mark).filter { $0.path == "/_matrix/client/v3/keys/upload" }
            let app = try await scenario.launch(.app)
            let relogged = try await scenario.logIn(again: account.user)
            let fresh = try await app.provision(relogged, homeserver: scenario.homeserver)
            try await app.waitForOwning(fresh.key)
            try await scenario.waitForDeviceKeys(of: fresh)
            try await scenario.deleteDevice(account.user.deviceID, of: relogged)
            let devices = try await bob.devices(of: account.user.userID)

            // Assert
            #expect(stage.contains("retired"))
            #expect(uploadsForOldDevice.isEmpty)
            #expect(relogged.deviceID != account.user.deviceID)
            #expect(devices == [relogged.deviceID.rawValue])
        }
    }
}

extension SystemHost {
    /// The registry stage of `account` as this host's `status` answers it.
    func stage(of account: AccountKey) async throws -> String? {
        try await command("status").member("accounts").elements().first { (try? $0.decode(AccountKey.self, at: "account")) == account }
            .flatMap { try? $0.decode(String.self, at: "stage") }
    }
}

extension SystemScenario {
    /// Claims one of `account`'s device's one-time keys as `claimer`, at the server directly.
    func claimOneTimeKey(of account: SystemAccount, as claimer: TestAccount) async throws {
        _ = try await instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/keys/claim",
                body: [
                    "one_time_keys": [
                        JSONKey(account.user.userID.rawValue): [JSONKey(account.user.deviceID.rawValue): "signed_curve25519"]
                    ]
                ]),
            as: claimer
        ).requiring(status: 200..<300, path: "keys/claim")
    }

    /// A new device of `user` from a password login at the server.
    func logIn(again user: TestAccount) async throws -> TestAccount {
        let response = try await instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(user.userID.rawValue)],
                    "password": .string(user.password),
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login")
        let root = try response.document().root
        return TestAccount(
            userID: user.userID, deviceID: try root.decode(DeviceId.self, at: "device_id"), accessToken: try root.decode(String.self, at: "access_token"),
            password: user.password)
    }

    /// Deletes `device` of `user` at the server through the password stage of user-interactive authentication.
    func deleteDevice(_ device: DeviceId, of user: TestAccount) async throws {
        let path = "/_matrix/client/v3/devices/\(device.rawValue)"
        let challenge = try await instance.request(RawAdminRequest(method: .delete, path: path, body: [:]), as: user)
        let session = try challenge.document().root.decode(String.self, at: "session")
        _ = try await instance.request(
            RawAdminRequest(
                method: .delete, path: path,
                body: [
                    "auth": [
                        "type": "m.login.password", "session": .string(session), "password": .string(user.password),
                        "identifier": ["type": "m.id.user", "user": .string(user.userID.rawValue)],
                    ]
                ]),
            as: user
        ).requiring(status: 200..<300, path: "delete device")
    }
}
