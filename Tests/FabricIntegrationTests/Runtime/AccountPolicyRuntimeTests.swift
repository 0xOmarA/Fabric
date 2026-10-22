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
@Suite(.serialized, .scratchDirectory)
struct AccountPolicyRuntimeTests {
    /// `m.3pid_changes: false`: adding and removing a contact end without `POST /account/3pid/add` or `/delete`.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(3)))
    func threePidAddIsRefusedWithoutARequestWhenTheServerDisallowsIt() async throws {
        try await PolicyRun.with(capabilities: ["m.3pid_changes": ["enabled": false]]) { run in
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
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(3)))
    func profileEditOfAServerManagedFieldSendsNothing() async throws {
        try await PolicyRun.with(capabilities: ["m.profile_fields": ["enabled": true, "disallowed": ["avatar_url"]]]) { run in
            // Arrange
            let avatar = ProfileEditOperation.set(field: "avatar_url", value: "mxc://example.org/managed")
            let name = ProfileEditOperation.set(field: "displayname", value: "Policy Alice")

            // Act
            let avatarEnd = await run.operations.run(avatar, responder: CancellingSheet())
            let nameEnd = await run.operations.run(name, responder: CancellingSheet())
            let avatarPuts = try await run.requests { $0.method == "PUT" && $0.path.contains("/profile/") && $0.path.hasSuffix("/avatar_url") }
            let namePuts = try await run.requests { $0.method == "PUT" && $0.path.contains("/profile/") && $0.path.hasSuffix("/displayname") }

            // Assert
            #expect(avatarEnd == .ended(.failed(.notPermittedByServer)))
            #expect(nameEnd == .ended(.succeeded))
            #expect(avatarPuts.isEmpty)
            #expect(namePuts.map(\.status) == [200])
            #expect(try await run.displayName() == "Policy Alice")
        }
    }

    /// Without `m.account_moderation` the administrator's lock of bob is withheld: no `PUT /admin/lock/{userId}`.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(3)))
    func adminLockIsWithheldWithoutModerationCapability() async throws {
        try await PolicyRun.with(capabilities: [:]) { run in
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
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(3)))
    func adminLockSucceedsWhenTheCapabilityGrantsIt() async throws {
        try await PolicyRun.with(capabilities: ["m.account_moderation": ["lock": true]]) { run in
            // Arrange
            let bob = try await run.scenario.instance.registerUser(prefix: "bob")

            // Act
            let end = await run.operations.run(AdminModerationOperation(user: bob.userID, action: .lock(.on)), responder: CancellingSheet())
            let locks = try await run.requests { $0.method == "PUT" && $0.path.contains("/admin/lock/") }

            // Assert
            #expect(end == .ended(.succeeded))
            #expect(locks.map(\.status) == [200])
            #expect(try await run.locked(bob) == true)
        }
    }

    /// `m.change_password: false`: the change is withheld before `POST /account/password`, so no password sheet is
    /// asked and the old password still signs in.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(3)))
    func changePasswordWithheldWhenCapabilityDisabled() async throws {
        try await PolicyRun.with(capabilities: ["m.change_password": ["enabled": false]]) { run in
            // Arrange
            let change = ChangePasswordOperation(newPassword: Passphrase("a-new-password-for-alice"), otherSessions: .keep)
            let sheet = CancellingSheet()

            // Act
            let end = await run.operations.run(change, responder: sheet)
            let changes = try await run.requests { $0.path == "/_matrix/client/v3/account/password" }

            // Assert
            #expect(end == .ended(.failed(.notPermittedByServer)))
            #expect(changes.isEmpty)
            #expect(sheet.asked == false)
        }
    }
}

/// One signed-in device whose owner runs in the production `ProcessRuntime`, with `/capabilities` answered by the proxy,
/// and the settings' operations over that owner.
struct PolicyRun: Sendable {
    /// The scenario.
    let scenario: RuntimeScenario
    /// The device.
    let device: RuntimeDevice
    /// The settings' runner of account operations over the device's owner.
    let operations: OwnerOperations

    /// Runs `body` with the proxy answering `GET /capabilities` with `capabilities` before the runtime starts, so its
    /// server facts refresh and every read of the policy see that document; quits the runtime afterwards.
    static func with(capabilities: JSONValue, _ body: @Sendable (PolicyRun) async throws -> Void) async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            let device = try await scenario.signIn("policy")
            let document: JSONValue = ["capabilities": capabilities]
            _ = try await scenario.proxy.addRule(
                .exactPath("/_matrix/client/v3/capabilities", method: .get), .replace(ReplacementResponse(status: 200, body: .json(document)), forward: .never))
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let owner = try await scenario.owner(of: device, in: runtime)
            let access = OwnerAccess(
                account: device.account.key, coordinator: runtime.coordinator, attention: scenario.environment.attention, time: scenario.environment.time,
                feed: owner.feed)
            let operations = OwnerOperations(
                owner: access, readers: owner.readers, feed: owner.feed,
                context: UIAContext(homeserver: scenario.homeserver, user: .user(device.user.userID.rawValue)))
            let result: Result<Void, any Error>
            do {
                try await body(PolicyRun(scenario: scenario, device: device, operations: operations))
                result = .success(())
            } catch {
                result = .failure(error)
            }
            await runtime.quit(.terminating)
            await running.value
            try result.get()
        }
    }

    /// The proxy's log entries `matching`, since the scenario started.
    func requests(_ matching: (ProxyLogEntry) -> Bool) async throws -> [ProxyLogEntry] {
        try await scenario.proxy.log().filter(matching)
    }

    /// The device user's display name as tuwunel stores it.
    func displayName() async throws -> String {
        let path = "/_matrix/client/v3/profile/\(device.user.userID.rawValue)/displayname"
        let response = try await scenario.instance.request(RawAdminRequest(method: .get, path: path), as: device.user)
            .requiring(status: 200..<300, path: path)
        return try response.document().root.decode(String.self, at: "displayname")
    }

    /// Whether tuwunel reports `user` locked, read by the device's user, the server's administrator.
    func locked(_ user: TestAccount) async throws -> Bool {
        let path = "/_matrix/client/v1/admin/lock/\(user.userID.rawValue)"
        let response = try await scenario.instance.request(RawAdminRequest(method: .get, path: path), as: device.user).requiring(status: 200..<300, path: path)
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
