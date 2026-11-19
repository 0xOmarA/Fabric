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
    @Test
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
    @Test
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

    /// Token-only edits run in the order the user made them within their lane: the two display-name edits run in the
    /// profile's lane (`LaneKey.profile`), so the second is never overtaken by the first and ends on the server, and a
    /// device rename, in another lane, shows in `GET /devices`; none of them parks. The engine runs until
    /// both the rename and the second name are gone, since separate lanes drain independently. A name write is an
    /// idempotent PUT, so the engine may send one again after an attempt that failed in transit (seen under load,
    /// 2026-11-19: "Alice One" sent twice, then "Alice Two"); the order is what must hold: every "Alice One" before the
    /// first "Alice Two", "Alice Two" last, and "Alice Two" on the server.
    @Test
    func profileEditsAndRenameApplyInOrder() async throws {
        try await AccountOperationHarness.with { harness in
            // Arrange
            let firstEdit = try await harness.submit(AccountOperationCommand(ProfileEditOperation.set(field: "displayname", value: "Alice One")))
            let secondEdit = try await harness.submit(AccountOperationCommand(ProfileEditOperation.set(field: "displayname", value: "Alice Two")))
            let rename = try await harness.submit(
                DeviceManagementCommand.rename(RenameDeviceOperation(device: harness.alice.deviceID, name: "Work laptop")))

            // Act
            let settled = try await harness.run(until: rename, settles: .gone)
            let named = try await harness.run(until: secondEdit, settles: .gone)

            // Assert
            #expect(settled == .gone)
            #expect(named == .gone)
            #expect(try await harness.standing(of: firstEdit) == .gone)
            #expect(try await harness.standing(of: secondEdit) == .gone)
            #expect(try await harness.displayName() == "Alice Two")
            #expect(try await harness.deviceName(harness.alice.deviceID) == "Work laptop")
            let one = Array(#"{"displayname":"Alice One"}"#.utf8)
            let two = Array(#"{"displayname":"Alice Two"}"#.utf8)
            let bodies = harness.sender.requests(.setProfileField).map(\.body)
            // Repeats of one write collapse to one: what is left is the order the server was asked in.
            let asked = bodies.reduce(into: [[UInt8]]()) { kept, body in
                if kept.last != body {
                    kept.append(body)
                }
            }
            #expect(asked == [one, two], "\(bodies.map { String(decoding: $0, as: UTF8.self) })")
        }
    }

    /// A password change behind UIA keeps the other sessions (`logout_devices: false`, EI 3.1): afterwards the new
    /// password signs in, the old one does not, and both Fabric's own token and a second device alice signed in before
    /// the change still work. Each run of the engine waits on the store's commits, never on a clock.
    @Test
    func passwordChangeKeepsOtherSessions() async throws {
        try await AccountOperationHarness.with { harness in
            // Arrange
            let other = try await harness.secondDevice()
            let change = ChangePasswordOperation(newPassword: try StrongPassword("A-new-password-for-alice-1"), otherSessions: .keep)
            let intent = try await harness.submit(AccountOperationCommand(change))
            try await harness.run(until: intent, settles: .parked)
            try await harness.answer(intent, as: ChangePasswordOperation.self, with: .password(Passphrase(harness.alice.password)))

            // Act
            let settled = try await harness.run(until: intent, settles: .gone)

            // Assert
            #expect(settled == .gone)
            #expect(try await harness.passwordLogin("A-new-password-for-alice-1") == 200)
            #expect(try await harness.passwordLogin(harness.alice.password) == 403)
            #expect(try await harness.tokenAccepted(harness.alice))
            #expect(try await harness.tokenAccepted(other))
        }
    }

    /// Server moderation (`admin.yaml`, ES 3.1): the owner, signed in as the server's operator (its administrator), locks and suspends bob through
    /// `edge.adminModeration` intents run by the engine, and the account reads show each state tuwunel then holds
    /// (on after the lock or suspension, off after it is lifted); the whois read answers for bob with his
    /// session's connection (tuwunel 1.9.3 keys every session of the answer by the empty text instead of the
    /// device ID, so the session is unattributed). Bob, who is no administrator, gets the typed `M_FORBIDDEN` from the reads and from
    /// the operation's request, which his facts claim `m.account_moderation` grants so that it reaches tuwunel (the
    /// operator's operations read tuwunel's own capabilities, which grant it both actions).
    @Test
    func adminBehavesAgainstTuwunel() async throws {
        try await AccountOperationHarness.with(owner: .serverOperator) { harness in
            // Arrange
            let bob = try await harness.server.registerUser(prefix: "bob")
            let reads = AccountReads(context: harness.context)
            let bobContext = try harness.context(
                of: bob, key: try AccountKey("11bb22cc33dd44ee55ff667788990011"), facts: FixedPolicyFacts(.moderating))
            let trace = TraceID.random()

            // Act
            var locks: [ModerationSwitch] = []
            var suspensions: [ModerationSwitch] = []
            for action in [ModerationAction.lock(.on), .lock(.off), .suspend(.on), .suspend(.off)] {
                let intent = try await harness.submit(AccountOperationCommand(AdminModerationOperation(user: bob.userID, action: action)))
                try await harness.run(until: intent, settles: .gone)
                switch action {
                case .lock: locks.append(try await reads.lock(of: bob.userID, trace: trace))
                case .suspend: suspensions.append(try await reads.suspension(of: bob.userID, trace: trace))
                }
            }
            let whois = try await reads.whois(bob.userID, trace: trace)
            let bobReads = AccountReads(context: bobContext)
            let refusedLock = await netOutcome { () async throws(NetworkFailure) in try await bobReads.lock(of: harness.alice.userID, trace: trace) }
            let refusedSuspension = await netOutcome { () async throws(NetworkFailure) in
                try await bobReads.suspension(of: harness.alice.userID, trace: trace)
            }
            let refusedWhois = await netOutcome { () async throws(NetworkFailure) in try await bobReads.whois(harness.alice.userID, trace: trace) }
            let refusedOperation = await Self.remoteFailure(
                AdminModerationOperation(user: harness.alice.userID, action: .lock(.on)), in: bobContext)

            // Assert
            #expect(locks == [.on, .off])
            #expect(suspensions == [.on, .off])
            #expect(harness.sender.requests(.setAdminLockUser).map(\.body) == [Array(#"{"locked":true}"#.utf8), Array(#"{"locked":false}"#.utf8)])
            #expect(
                harness.sender.requests(.setAdminSuspendUser).map(\.body) == [Array(#"{"suspended":true}"#.utf8), Array(#"{"suspended":false}"#.utf8)])
            #expect(whois.user == bob.userID)
            #expect(whois.devices.map(\.device) == [.unattributed])
            #expect(whois.devices.flatMap(\.connections).compactMap(\.ip).isEmpty == false)
            #expect(refusedLock.networkFailure == .rejected(.forbidden, status: 403))
            #expect(refusedSuspension.networkFailure == .rejected(.forbidden, status: 403))
            #expect(refusedWhois.networkFailure == .rejected(.forbidden, status: 403))
            #expect(refusedOperation == .rejected(try ErrorCode("M_FORBIDDEN")))
        }
    }

    /// One device of the Sessions view (`GET /devices/{deviceId}`): after a rename through `edge.deviceManagement`
    /// the read shows the new name, and a device tuwunel does not know is the typed `M_NOT_FOUND`.
    @Test
    func deviceReadShowsTheRenameAndAnUnknownDeviceIsNotFound() async throws {
        try await AccountOperationHarness.with { harness in
            // Arrange
            let reads = AccountReads(context: harness.context)
            let missing = try DeviceId("NOSUCHDEVICE")
            let rename = try await harness.submit(
                DeviceManagementCommand.rename(RenameDeviceOperation(device: harness.alice.deviceID, name: "Studio Mac")))
            try await harness.run(until: rename, settles: .gone)

            // Act
            let device = try await reads.device(harness.alice.deviceID, trace: TraceID.random())
            let unknown = await netOutcome { () async throws(NetworkFailure) in
                try await reads.device(missing, trace: TraceID.random())
            }

            // Assert
            #expect(device.deviceId == harness.alice.deviceID)
            #expect(device.displayName == "Studio Mac")
            #expect(unknown.networkFailure == .rejected(.notFound, status: 404))
            #expect(harness.sender.requests(.getDevice).count == 2)
        }
    }

    /// Settings → Email and phone against tuwunel (`administrative_contact.yaml`): the list of an account without
    /// contacts is empty; tuwunel has no mail or SMS sender, so the email token request is the typed
    /// `M_THREEPID_DENIED` and the phone one `M_THREEPID_MEDIUM_NOT_SUPPORTED`; an add through
    /// `edge.threePid` ends with tuwunel's `M_THREEPID_DENIED`, and once the user dismissed it a removal succeeds
    /// with the address in its body. tuwunel itself lists `m.3pid_changes: false`, which withholds both operations
    /// before they are sent (EI 1.34), so the proxy answers `/capabilities` as a server that allows contact changes
    /// for the operations to reach tuwunel's endpoints.
    @Test
    func contactsListTokenRequestsAddAndDeleteAgainstTuwunel() async throws {
        try await AccountOperationHarness.with { harness in
            // Arrange
            let listed = try await harness.raw(.get, "/_matrix/client/v3/capabilities", as: harness.alice).requiring(status: 200..<300, path: "capabilities")
            let tuwunelAllows = try listed.document().root.member("capabilities").member("m.3pid_changes").decode(Bool.self, at: "enabled")
            _ = try await harness.proxy.addRule(
                .exactPath("/_matrix/client/v3/capabilities", method: .get),
                .replace(ReplacementResponse(status: 200, body: .json(["capabilities": ["m.3pid_changes": ["enabled": true]]])), forward: .never))
            let reads = AccountReads(context: harness.context)
            let tokens = ValidationTokens(sender: harness.sender)
            let homeserver = harness.context.homeserver
            let add = try await harness.submit(ThreePidCommand(.add(ValidatedContact(sid: "no-such-session", clientSecret: "secret123"))))
            let remove = try await harness.submit(ThreePidCommand(.remove(medium: .email, address: "alice@example.org")))
            let number = try PhoneNumber(country: "GB", number: "07700900000")

            // Act
            let contacts = try await reads.contacts(trace: TraceID.random())
            let email = await netOutcome { () async throws(NetworkFailure) in
                try await tokens.contactEmail("alice@example.org", at: homeserver, trace: TraceID.random())
            }
            let phone = await netOutcome { () async throws(NetworkFailure) in
                try await tokens.contactPhone(number, at: homeserver, trace: TraceID.random())
            }
            try await harness.run(until: add, settles: .gone)
            let addReason = try await harness.terminalReason(of: add)
            let dismissed = try await harness.dismiss(add)
            let removed = try await harness.run(until: remove, settles: .gone)

            // Assert
            let emailBody = try JSONDocument.parse(harness.sender.requests(.requestTokenTo3PIDEmail).first?.body ?? []).root
            #expect(tuwunelAllows == false)
            #expect(contacts.isEmpty)
            #expect(email.networkFailure == .rejected(.threepidDenied, status: 403))
            #expect(phone.networkFailure == .rejected(.threepidMediumNotSupported, status: 400))
            #expect(try emailBody.decode(String.self, at: "email") == "alice@example.org")
            #expect(try emailBody.decode(Int64.self, at: "send_attempt") == 1)
            #expect(try emailBody.decode(String.self, at: "client_secret").count == 32)
            #expect(addReason == .rejected(try ErrorCode("M_THREEPID_DENIED")))
            #expect(dismissed == .cancelled)
            #expect(removed == .gone)
            #expect(harness.sender.requests(.delete3pidFromAccount).map(\.body) == [Array(#"{"medium":"email","address":"alice@example.org"}"#.utf8)])
        }
    }

    /// tuwunel does not serve binding or unbinding (ES 3.1 tuwunel ✗): both requests reach it through
    /// `edge.threePid` and end with the typed `M_UNRECOGNIZED` the intent records.
    @Test
    func bindAndUnbindAreRefusedAsUnrecognizedByTuwunel() async throws {
        try await AccountOperationHarness.with { harness in
            // Arrange
            let binding = IdentityServerBinding(
                contact: ValidatedContact(sid: "abc123987", clientSecret: "d0nt-T3ll"), server: try IdentityServerURL(validating: "https://example.org"))
            let bind = try await harness.submit(ThreePidCommand(.bind(binding)))
            let unbind = try await harness.submit(ThreePidCommand(.unbind(medium: .email, address: "alice@example.org", identityServer: .remembered)))

            // Act
            try await harness.run(until: bind, settles: .gone)
            let bindReason = try await harness.terminalReason(of: bind)
            _ = try await harness.dismiss(bind)
            try await harness.run(until: unbind, settles: .gone)
            let unbindReason = try await harness.terminalReason(of: unbind)

            // Assert
            let unrecognized = try ErrorCode("M_UNRECOGNIZED")
            #expect(bindReason == .rejected(unrecognized))
            #expect(unbindReason == .rejected(unrecognized))
            #expect(harness.sender.requests(.bind3PID).count == 1)
            #expect(harness.sender.requests(.unbind3pidFromAccount).count == 1)
        }
    }

    /// "Forgot password" against tuwunel (`password_management.yaml`): the email token request is served but
    /// tuwunel sends no mail, so it answers the typed `M_THREEPID_DENIED`; the phone token request has no route
    /// (ES 3.1 tuwunel ✗) and is the typed `M_UNRECOGNIZED` 404. Neither carries a token.
    @Test
    func passwordResetTokenRequestsAnswerTypedErrorsFromTuwunel() async throws {
        try await AccountOperationHarness.with { harness in
            // Arrange
            let tokens = ValidationTokens(sender: harness.sender)
            let homeserver = harness.context.homeserver
            let number = try PhoneNumber(country: "GB", number: "07700900000")

            // Act
            let email = await netOutcome { () async throws(NetworkFailure) in
                try await tokens.passwordResetEmail("alice@example.org", at: homeserver, trace: TraceID.random())
            }
            let phone = await netOutcome { () async throws(NetworkFailure) in
                try await tokens.passwordResetPhone(number, at: homeserver, trace: TraceID.random())
            }

            // Assert
            let log = try await harness.proxy.log().filter { $0.path.hasPrefix("/_matrix/client/v3/account/password/") }
            #expect(email.networkFailure == .rejected(.threepidDenied, status: 403))
            #expect(phone.networkFailure == .rejected(.unrecognized, status: 404))
            #expect(log.map(\.path) == ["/_matrix/client/v3/account/password/email/requestToken", "/_matrix/client/v3/account/password/msisdn/requestToken"])
            #expect(harness.sender.requests(.requestTokenToResetPasswordEmail).count == 1)
        }
    }

    /// The rejection the intent kind of `operation` records for its request in `context`.
    private static func remoteFailure<Operation: AccountOperation>(_ operation: Operation, in context: OperationContext) async -> RemoteFailure? {
        do throws(RemoteFailure) {
            _ = try await AccountOperationKind<Operation>(context: context).runRemote(.send, AccountOperationPayload(operation), trace: TraceID.random())
            return nil
        } catch {
            return error
        }
    }
}

/// Server-side reads of the operation tests.
extension AccountOperationHarness {
    /// The master key tuwunel publishes for alice, as another user sees it.
    func publishedMasterKey() async throws -> String {
        let observer = try await server.registerUser(prefix: "observer")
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
        let response = try await server.request(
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
        return try await server.request(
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
