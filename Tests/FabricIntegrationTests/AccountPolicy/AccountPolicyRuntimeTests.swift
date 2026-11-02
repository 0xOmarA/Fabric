import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Synchronization
import Testing

/// The account-management policy through the production composition against tuwunel (owner decision 15, EI 1.34;
/// `capabilities.yaml`, `administrative_contact.yaml`, `profile.yaml`, `admin.yaml`, `password_management.yaml`): the
/// settings' `OwnerOperations` runs each operation in the owner `ProcessRuntime` composed, whose server facts come from
/// tuwunel through the fault proxy, which answers `/capabilities` with the document the test names. A request the
/// capability withholds never reaches the proxy and ends `notPermittedByServer`; one it allows reaches tuwunel.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1))
struct AccountPolicyRuntimeTests {
    /// `m.3pid_changes: false`: adding and removing a contact end without `POST /account/3pid/add` or `/delete`.
    @Test func threePidAddIsRefusedWithoutARequestWhenTheServerDisallowsIt() async throws {
        try await AccountPolicyRun.with(capabilities: ["m.3pid_changes": ["enabled": false]]) { run in
            // Arrange
            let add = AdministrativeContactOperation.add(ValidatedContact(sid: "no-such-session", clientSecret: "secret123"))
            let remove = AdministrativeContactOperation.remove(medium: .email, address: "alice@example.org")

            // Act
            let added = await run.operations.run(add, responder: CancellingSheet())
            let removed = await run.operations.run(remove, responder: CancellingSheet())
            let requests = try await run.requests { $0.path.hasPrefix("/_matrix/client/v3/account/3pid") }

            // Assert
            #expect(added == .ended(.failed(.notPermittedByServer)))
            #expect(removed == .ended(.failed(.notPermittedByServer)))
            #expect(requests.isEmpty)
        }
    }

    /// `m.profile_fields` disallowing `avatar_url`: the avatar edit sends no `PUT /profile/{user}/avatar_url`, while the
    /// display name edit reaches tuwunel and is stored there.
    @Test func profileEditOfAServerManagedFieldSendsNothing() async throws {
        try await AccountPolicyRun.with(capabilities: ["m.profile_fields": ["enabled": true, "disallowed": ["avatar_url"]]]) { run in
            // Arrange
            let avatar = ProfileEditOperation.set(field: "avatar_url", value: "mxc://example.org/managed")
            let name = ProfileEditOperation.set(field: "displayname", value: "Policy Alice")

            // Act
            let avatarEnd = await run.operations.run(avatar, responder: CancellingSheet())
            let nameEnd = await run.operations.run(name, responder: CancellingSheet())
            let avatarPuts = try await run.profileRequests("PUT", field: "avatar_url")
            let namePuts = try await run.profileRequests("PUT", field: "displayname")
            let stored = try await run.profileText("displayname", of: run.user)

            // Assert
            #expect(avatarEnd == .ended(.failed(.notPermittedByServer)))
            #expect(nameEnd == .ended(.succeeded))
            #expect(avatarPuts.isEmpty)
            #expect(namePuts.map(\.status) == [200])
            #expect(stored == "Policy Alice")
        }
    }

    /// Without `m.account_moderation` the administrator's lock of bob is withheld: no `PUT /admin/lock/{userId}`.
    @Test func adminLockIsWithheldWithoutModerationCapability() async throws {
        try await AccountPolicyRun.with(capabilities: [:], signedIn: .administrator) { run in
            // Arrange
            let bob = try await run.scenario.instance.registerUser(prefix: "bob")

            // Act
            let end = await run.operations.run(AdminModerationOperation(user: bob.userID, action: .lock(.on)), responder: CancellingSheet())
            let locks = try await run.requests { $0.path.contains("/admin/lock/") }

            // Assert
            #expect(end == .ended(.failed(.notPermittedByServer)))
            #expect(locks.isEmpty)
        }
    }

    /// With `m.account_moderation: {lock: true}` the same lock reaches tuwunel, which then reports bob locked.
    @Test func adminLockSucceedsWhenTheCapabilityGrantsIt() async throws {
        try await AccountPolicyRun.with(capabilities: ["m.account_moderation": ["lock": true]], signedIn: .administrator) { run in
            // Arrange
            let bob = try await run.scenario.instance.registerUser(prefix: "bob")

            // Act
            let end = await run.operations.run(AdminModerationOperation(user: bob.userID, action: .lock(.on)), responder: CancellingSheet())
            let locks = try await run.requests { $0.method == "PUT" && $0.path.contains("/admin/lock/") }
            let locked = try await Self.locked(bob, readBy: run.user, in: run)

            // Assert
            #expect(end == .ended(.succeeded))
            #expect(locks.map(\.status) == [200])
            #expect(locked == true)
        }
    }

    /// `m.change_password: false`: the change is withheld before `POST /account/password`, so no password sheet is
    /// asked. Only the account's own (authenticated) change counts: the sign-in page's reset probe is an anonymous
    /// `POST /account/password` sent before the account exists (CR-W5-15), which the capability does not govern.
    @Test func changePasswordWithheldWhenCapabilityDisabled() async throws {
        try await AccountPolicyRun.with(capabilities: ["m.change_password": ["enabled": false]]) { run in
            // Arrange
            let change = ChangePasswordOperation(newPassword: try StrongPassword("A-new-password-for-alice-1"), otherSessions: .keep)
            let sheet = CancellingSheet()

            // Act
            let end = await run.operations.run(change, responder: sheet)
            let changes = try await run.requests { $0.path == "/_matrix/client/v3/account/password" && $0.accessToken != nil }

            // Assert
            #expect(end == .ended(.failed(.notPermittedByServer)))
            #expect(changes.isEmpty)
            #expect(sheet.asked == false)
        }
    }

    /// Whether tuwunel reports `user` locked, read by the server's administrator `reader`.
    static func locked(_ user: TestAccount, readBy reader: TestAccount, in run: AccountPolicyRun) async throws -> Bool {
        let path = "/_matrix/client/v1/admin/lock/\(AccountPolicyRun.encoded(user.userID.rawValue))"
        let response = try await run.scenario.instance.request(RawAdminRequest(method: .get, path: path), as: reader).requiring(status: 200..<300, path: path)
        return try response.document().root.decode(Bool.self, at: "locked")
    }
}

/// An authentication sheet that cancels whatever it is asked and remembers that it was asked.
final class CancellingSheet: UIAResponder {
    /// Whether a stage was asked.
    private let state = Mutex(false)

    /// Whether a stage was asked.
    var asked: Bool {
        state.withLock { $0 }
    }

    /// Cancels.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        state.withLock { $0 = true }
        return .cancel
    }
}
