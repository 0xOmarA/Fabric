import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Account operations against tuwunel (EI 1.34, ES 1.4.5; A10, C67): UIA-guarded requests park with their
/// challenge persisted, resume at the same session after a kill, re-prompt on a wrong password, and token-only
/// edits apply in order. L1: tuwunel runs the UIA sessions and holds the resulting state.
@Suite(.scratchDirectory)
struct AccountOperationIntegrationTests {
    /// The UIA part of a cross-signing reset: replacing existing cross-signing keys answers 401 with a password
    /// flow; the intent parks with the challenge in its payload, the process is killed, and in the next process
    /// the sheet answers from the stored challenge. The new owner resends with the same UIA session and tuwunel
    /// publishes the new master key (A10; the full 13-step reset journal is W8.2's).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func crossSigningResetKilledAfterUia401ResumesToCompletion() async throws {
        try await AccountOperationHarness.with { harness in
            // Arrange
            let first = try CrossSigningResetOperation.master(of: harness.alice.userID, key: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
            _ = try await harness.raw(.post, "/_matrix/client/v3/keys/device_signing/upload", body: ["master_key": first.jsonValue()], as: harness.alice)
                .requiring(status: 200..<300, path: "device_signing/upload")
            let replacement = try CrossSigningResetOperation.master(of: harness.alice.userID, key: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB")
            let intent = try await harness.submit(AccountOperationCommand(CrossSigningResetOperation(master: replacement)))
            let parked = try await harness.run(until: intent, settles: .parked)
            guard case .awaitingUser(let challenge) = try await harness.progress(of: intent, as: CrossSigningResetOperation.self) else {
                Issue.record("the parked intent holds no challenge")
                return
            }

            // Act
            let request = try await harness.answer(intent, as: CrossSigningResetOperation.self, with: .password(Passphrase(harness.alice.password)))
            let settled = try await harness.run(until: intent, settles: .gone)

            // Assert
            let uploads = harness.sender.requests(.uploadCrossSigningKeys)
            let resent = try JSONDocument.parse(uploads.last?.body ?? []).root
            #expect(parked == .parked)
            #expect(request.step == .collectPassword(.user(harness.alice.userID.rawValue)))
            #expect(settled == .gone)
            #expect(uploads.count == 2)
            #expect(try resent.member("auth").decode(String.self, at: "session") == challenge.session?.rawValue)
            #expect(try await harness.publishedMasterKey() == "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB")
        }
    }

    /// A wrong password re-prompts with the server's rejection shown instead of ending the operation (C67); the
    /// right one deletes alice's second device, which the deletion's read-back of `GET /devices` confirms, and
    /// tuwunel no longer accepts that device's token. The request reaches the operation through ES's
    /// `edge.deviceManagement` command.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func wrongPasswordRepromptsThenDeviceDeletionIsReadBack() async throws {
        try await AccountOperationHarness.with { harness in
            // Arrange
            let second = try await harness.secondDevice()
            let intent = try await harness.submit(DeviceManagementCommand.delete(DeleteDevicesOperation(devices: [second.deviceID])))
            try await harness.run(until: intent, settles: .parked)
            try await harness.answer(intent, as: DeleteDevicesOperation.self, with: .password(Passphrase("not the password")))
            let reparked = try await harness.run(until: intent, settles: .parked)
            guard case .awaitingUser(let rejected) = try await harness.progress(of: intent, as: DeleteDevicesOperation.self) else {
                Issue.record("the intent did not park again for the password")
                return
            }

            // Act
            try await harness.answer(intent, as: DeleteDevicesOperation.self, with: .password(Passphrase(harness.alice.password)))
            let settled = try await harness.run(until: intent, settles: .gone)

            // Assert
            #expect(reparked == .parked)
            #expect(rejected.stageError == .rejected(.forbidden))
            #expect(settled == .gone)
            #expect(try await harness.deviceIDs().contains(second.deviceID) == false)
            #expect(try await harness.tokenAccepted(second) == false)
            #expect(harness.sender.requests(.getDevices).count >= 1)
        }
    }

    /// Token-only edits run in the account-security lane in the order the user made them: two display-name edits
    /// end with the second one on the server, and a device rename shows in `GET /devices`; none of them parks.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func profileEditsAndRenameApplyInOrder() async throws {
        try await AccountOperationHarness.with { harness in
            // Arrange
            let firstEdit = try await harness.submit(AccountOperationCommand(ProfileEditOperation.set(field: "displayname", value: "Alice One")))
            let secondEdit = try await harness.submit(AccountOperationCommand(ProfileEditOperation.set(field: "displayname", value: "Alice Two")))
            let rename = try await harness.submit(
                DeviceManagementCommand.rename(RenameDeviceOperation(device: harness.alice.deviceID, name: "Work laptop")))

            // Act
            let settled = try await harness.run(until: rename, settles: .gone)

            // Assert
            #expect(settled == .gone)
            #expect(try await harness.standing(of: firstEdit) == .gone)
            #expect(try await harness.standing(of: secondEdit) == .gone)
            #expect(try await harness.displayName() == "Alice Two")
            #expect(try await harness.deviceName(harness.alice.deviceID) == "Work laptop")
            #expect(harness.sender.requests(.setProfileField).map(\.body) == [
                Array(#"{"displayname":"Alice One"}"#.utf8), Array(#"{"displayname":"Alice Two"}"#.utf8),
            ])
        }
    }

    /// A password change behind UIA keeps the other sessions (`logout_devices: false`, EI 3.1): afterwards the new
    /// password signs in, the old one does not, and Fabric's own token still works.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func passwordChangeKeepsOtherSessions() async throws {
        try await AccountOperationHarness.with { harness in
            // Arrange
            let change = ChangePasswordOperation(newPassword: Passphrase("a-new-password-for-alice"), otherSessions: .keep)
            let intent = try await harness.submit(AccountOperationCommand(change))
            try await harness.run(until: intent, settles: .parked)
            try await harness.answer(intent, as: ChangePasswordOperation.self, with: .password(Passphrase(harness.alice.password)))

            // Act
            let settled = try await harness.run(until: intent, settles: .gone)

            // Assert
            #expect(settled == .gone)
            #expect(try await harness.passwordLogin("a-new-password-for-alice") == 200)
            #expect(try await harness.passwordLogin(harness.alice.password) == 403)
            #expect(try await harness.tokenAccepted(harness.alice))
        }
    }
}

/// Server-side reads of the operation tests.
extension AccountOperationHarness {
    /// The master key tuwunel publishes for alice, as another user sees it.
    func publishedMasterKey() async throws -> String {
        let observer = try await instance.registerUser(prefix: "observer")
        let response = try await raw(
            .post, "/_matrix/client/v3/keys/query", body: ["device_keys": [JSONKey(alice.userID.rawValue): .array([])]], as: observer
        ).requiring(status: 200..<300, path: "keys/query")
        guard let keys = try response.document().root.member("master_keys")[JSONKey(alice.userID.rawValue)]?.member("keys"),
            let first = try keys.members().first
        else {
            throw OperationHarnessError.missing("no master key")
        }
        return try first.value.string()
    }

    /// A second device of alice, signed in with her password.
    func secondDevice() async throws -> TestAccount {
        let localpart = String(alice.userID.rawValue.dropFirst().prefix { $0 != ":" })
        let response = try await instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: ["type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(localpart)], "password": .string(alice.password)]),
            as: nil
        ).requiring(status: 200..<300, path: "login")
        let root = try response.document().root
        return TestAccount(
            userID: alice.userID, deviceID: try DeviceId(try root.decode(String.self, at: "device_id")),
            accessToken: try root.decode(String.self, at: "access_token"), password: alice.password)
    }

    /// The status of a password login with `password`.
    func passwordLogin(_ password: String) async throws -> Int {
        let localpart = String(alice.userID.rawValue.dropFirst().prefix { $0 != ":" })
        return try await instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: ["type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(localpart)], "password": .string(password)]),
            as: nil
        ).status
    }

    /// Whether tuwunel accepts `account`'s token.
    func tokenAccepted(_ account: TestAccount) async throws -> Bool {
        try await raw(.get, "/_matrix/client/v3/account/whoami", as: account).status == 200
    }

    /// Alice's devices.
    func deviceIDs() async throws -> [DeviceId] {
        let response = try await raw(.get, "/_matrix/client/v3/devices", as: alice).requiring(status: 200..<300, path: "devices")
        return try response.document().root.member("devices").elements().map { try DeviceId(try $0.decode(String.self, at: "device_id")) }
    }

    /// The display name of one of alice's devices.
    func deviceName(_ device: DeviceId) async throws -> String? {
        let response = try await raw(.get, "/_matrix/client/v3/devices/\(device.rawValue)", as: alice).requiring(status: 200..<300, path: "device")
        return try response.document().root.decodeOptional(String.self, at: "display_name")
    }

    /// Alice's display name.
    func displayName() async throws -> String? {
        let response = try await raw(.get, "/_matrix/client/v3/profile/\(alice.userID.rawValue)/displayname", as: alice)
            .requiring(status: 200..<300, path: "profile")
        return try response.document().root.decodeOptional(String.self, at: "displayname")
    }
}
