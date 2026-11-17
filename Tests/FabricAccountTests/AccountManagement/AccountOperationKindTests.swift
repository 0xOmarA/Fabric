import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricStore
import FabricWork
import Foundation
import Testing

/// Account operations driven step by step through their intent kind, as the engine drives them (EI 1.34, ES 3.1):
/// each remote step against a scripted server, each response decided by the kind's pure `decide` (which `record`
/// returns inside the engine's transaction, writing nothing of its own), and the sheet's answers applied to the payload
/// the way `account.provideInteractiveAuth` applies them. The request bodies are what the server receives; no store
/// is involved.
struct AccountOperationKindTests {
    /// A deactivation asks for the password; a wrong one parks the intent again with the server's rejection shown
    /// instead of ending it (C67); the right one goes out in the same UIA session with the erase flag, and the
    /// intent succeeds.
    @Test func deactivationRepromptsOnAWrongPasswordThenSendsTheEraseFlagInTheSameSession() async throws {
        // Arrange
        let fixture = try OperationKindFixture.make()
        let session = try UIASessionID("deactivate-session")
        let flows = [UIAFlow(stages: [.password])]
        fixture.sender.script(.deactivateAccount, .failure(.interactiveAuthRequired(UIAChallenge(session: session, flows: flows))))
        fixture.sender.script(
            .deactivateAccount, .failure(.interactiveAuthRequired(UIAChallenge(session: session, flows: flows, stageError: .rejected(.forbidden)))))
        fixture.sender.script(.deactivateAccount, .value(DeactivateAccountResponse(idServerUnbindResult: .noSupport)))
        let kind = AccountOperationKind<DeactivateAccountOperation>(context: fixture.context)
        let start = AccountOperationPayload(DeactivateAccountOperation(erasure: .eraseContent))

        // Act
        let first = try await fixture.send(start, through: kind)
        let wrong = try fixture.answer(first, with: .password(Passphrase("not the password")))
        let second = try await fixture.send(wrong, through: kind)
        let right = try fixture.answer(second, with: .password(Passphrase("hunter2")))
        let third = try await fixture.sendToEnd(right, through: kind)

        // Assert
        let bodies = try fixture.sender.requests(.deactivateAccount).map { try JSONDocument.parse($0.body ?? []).root }
        #expect(first.authentication == .awaitingUser(UIAChallenge(session: session, flows: flows)))
        #expect(second.authentication == .awaitingUser(UIAChallenge(session: session, flows: flows, stageError: .rejected(.forbidden))))
        #expect(third == .succeeded)
        #expect(bodies.count == 3)
        #expect(try bodies.map { try $0.decode(Bool.self, at: "erase") } == [true, true, true])
        #expect(try bodies[0].decodeOptional(JSONObject.self, at: "auth") == nil)
        #expect(try bodies[1].member("auth").decode(String.self, at: "password") == "not the password")
        #expect(try bodies[2].member("auth").decode(String.self, at: "password") == "hunter2")
        #expect(try bodies[2].member("auth").decode(String.self, at: "session") == "deactivate-session")
    }

    /// The four administrative-contact actions send their requests: an add answers the password stage and carries
    /// the validated session, a removal, a binding and an unbinding go out with the account's token alone.
    @Test func administrativeContactActionsSendTheirBodiesThroughTheExchange() async throws {
        // Arrange
        let fixture = try OperationKindFixture.make()
        let session = try UIASessionID("add-session")
        fixture.sender.script(.add3PID, .failure(.interactiveAuthRequired(UIAChallenge(session: session, flows: [UIAFlow(stages: [.password])]))))
        fixture.sender.script(.add3PID, .value(JSONObject()))
        fixture.sender.script(.delete3pidFromAccount, .value(Delete3pidFromAccountResponse(idServerUnbindResult: .success)))
        fixture.sender.script(.bind3PID, .value(JSONObject()))
        fixture.sender.script(.unbind3pidFromAccount, .value(Unbind3pidFromAccountResponse(idServerUnbindResult: .success)))
        let kind = AccountOperationKind<AdministrativeContactOperation>(context: fixture.context)
        let contact = ValidatedContact(sid: "abc123987", clientSecret: "d0nt-T3ll")

        // Act
        let challenged = try await fixture.send(AccountOperationPayload(.add(contact)), through: kind)
        let added = try await fixture.sendToEnd(try fixture.answer(challenged, with: .password(Passphrase("hunter2"))), through: kind)
        let removed = try await fixture.sendToEnd(AccountOperationPayload(.remove(medium: .email, address: "alice@example.org")), through: kind)
        let bound = try await fixture.sendToEnd(AccountOperationPayload(.bind(try OperationKindFixture.specBinding)), through: kind)
        let unbound = try await fixture.sendToEnd(
            AccountOperationPayload(.unbind(medium: .email, address: "example@example.org", identityServer: .named("example.org"))), through: kind)

        // Assert
        let adds = try fixture.sender.requests(.add3PID).map { try Add3PIDRequest(json: try JSONDocument.parse($0.body ?? []).root) }
        let removal = try fixture.sender.requests(.delete3pidFromAccount).map {
            try Delete3pidFromAccountRequest(json: try JSONDocument.parse($0.body ?? []).root)
        }
        #expect([added, removed, bound, unbound] == [.succeeded, .succeeded, .succeeded, .succeeded])
        #expect(adds.map(\.sid) == ["abc123987", "abc123987"])
        #expect(adds.map(\.clientSecret) == ["d0nt-T3ll", "d0nt-T3ll"])
        #expect(adds[0].auth == nil)
        #expect(adds[1].auth?.session == session)
        #expect(removal == [Delete3pidFromAccountRequest(medium: .email, address: "alice@example.org")])
        #expect(fixture.sender.requests(.bind3PID).count == 1)
        #expect(fixture.sender.requests(.unbind3pidFromAccount).count == 1)
    }

    /// The binding and the unbinding send exactly the specification's request examples
    /// (`administrative_contact.yaml`), and an unbinding without a named identity server leaves `id_server` out so
    /// the homeserver uses the one it remembers.
    @Test func bindAndUnbindSendTheSpecificationExamples() async throws {
        // Arrange
        let fixture = try OperationKindFixture.make()
        fixture.sender.script(.bind3PID, .value(JSONObject()))
        fixture.sender.script(.unbind3pidFromAccount, .value(Unbind3pidFromAccountResponse(idServerUnbindResult: .success)), times: 2)
        let kind = AccountOperationKind<AdministrativeContactOperation>(context: fixture.context)
        let bindExample = try Bind3PIDRequest(
            json: try JSONDocument.parse(
                Array(#"{"id_server": "example.org", "id_access_token": "abc123_OpaqueString", "sid": "abc123987", "client_secret": "d0nt-T3ll"}"#.utf8)
            ).root)
        let unbindExample = try Unbind3pidFromAccountRequest(
            json: try JSONDocument.parse(Array(#"{"id_server": "example.org", "medium": "email", "address": "example@example.org"}"#.utf8)).root)

        // Act
        _ = try await fixture.sendToEnd(AccountOperationPayload(.bind(try OperationKindFixture.specBinding)), through: kind)
        _ = try await fixture.sendToEnd(
            AccountOperationPayload(.unbind(medium: .email, address: "example@example.org", identityServer: .named("example.org"))), through: kind)
        _ = try await fixture.sendToEnd(
            AccountOperationPayload(.unbind(medium: .email, address: "example@example.org", identityServer: .remembered)), through: kind)

        // Assert
        let binds = try fixture.sender.requests(.bind3PID).map { try Bind3PIDRequest(json: try JSONDocument.parse($0.body ?? []).root) }
        let unbinds = try fixture.sender.requests(.unbind3pidFromAccount).map {
            try Unbind3pidFromAccountRequest(json: try JSONDocument.parse($0.body ?? []).root)
        }
        #expect(binds == [bindExample])
        #expect(unbinds == [unbindExample, Unbind3pidFromAccountRequest(medium: .email, address: "example@example.org")])
    }

    /// A homeserver that does not serve binding or unbinding (tuwunel: 404 `M_UNRECOGNIZED`) ends the step with
    /// that code as a rejection the intent records, never a retry or a success.
    @Test func bindAndUnbindRefusedAsUnrecognizedEndWithTheTypedCode() async throws {
        // Arrange
        let fixture = try OperationKindFixture.make()
        fixture.sender.script(.bind3PID, .failure(.rejected(.unrecognized, status: 404)))
        fixture.sender.script(.unbind3pidFromAccount, .failure(.rejected(.unrecognized, status: 404)))
        let kind = AccountOperationKind<AdministrativeContactOperation>(context: fixture.context)

        // Act
        let bind = await fixture.failure(of: AccountOperationPayload(.bind(try OperationKindFixture.specBinding)), through: kind)
        let unbind = await fixture.failure(
            of: AccountOperationPayload(.unbind(medium: .email, address: "example@example.org", identityServer: .remembered)), through: kind)

        // Assert
        let unrecognized = try ErrorCode("M_UNRECOGNIZED")
        #expect(bind == .rejected(unrecognized))
        #expect(unbind == .rejected(unrecognized))
        #expect(kind.interpret(unrecognized, at: .send) == .failure)
    }

    /// A device deletion refused because the account is suspended or locked (`M_USER_SUSPENDED`, `M_USER_LOCKED`)
    /// fails its step as `needsUser(.accountRestricted)`, which parks the operation for the restriction instead of
    /// as a bare class the engine could take for an interactive-auth wait (CR-W0-17); a rejected token keeps its
    /// credential class.
    @Test func restrictedAccountRefusalParksTheOperationAccountRestricted() async throws {
        // Arrange
        let fixture = try OperationKindFixture.make()
        fixture.sender.script(.deleteDevices, .failure(.authentication(.accountRestricted(.suspended, reason: nil))))
        fixture.sender.script(.deleteDevices, .failure(.authentication(.accountRestricted(.locked, reason: nil))))
        fixture.sender.script(.deleteDevices, .failure(.authentication(.tokenRejected(generation: .initial, softLogout: .hard))))
        let kind = AccountOperationKind<DeleteDevicesOperation>(context: fixture.context)
        let payload = AccountOperationPayload(DeleteDevicesOperation(devices: [try DeviceId("OLDDEVICE")]))

        // Act
        let suspended = await fixture.failure(of: payload, through: kind)
        let locked = await fixture.failure(of: payload, through: kind)
        let rejectedToken = await fixture.failure(of: payload, through: kind)

        // Assert
        #expect(suspended == .needsUser(.accountRestricted))
        #expect(locked == .needsUser(.accountRestricted))
        #expect(rejectedToken == .classified(.credentialsRejected))
    }

    /// A device deletion the server accepts while its `GET /devices` keeps listing the device (a slow server, a proxy
    /// serving a cached list) is sent once and ends `notConfirmed`: it is not sent again for as long as the list lags,
    /// and a list that no longer names the device confirms it.
    @Test func deletionWhoseDeviceStaysListedIsSentOnceAndEndsNotConfirmed() async throws {
        // Arrange
        let old = try DeviceId("OLDDEVICE")
        let stillListed = GetDevicesResponse(devices: [ClientDevice(deviceId: old), ClientDevice(deviceId: try DeviceId("THISMAC"))])
        let lagging = try OperationKindFixture.make()
        lagging.sender.script(.deleteDevices, .value(JSONObject()), times: 4)
        lagging.sender.script(.getDevices, .value(stillListed), times: 4)
        let prompt = try OperationKindFixture.make()
        prompt.sender.script(.deleteDevices, .value(JSONObject()))
        prompt.sender.script(.getDevices, .value(GetDevicesResponse(devices: [ClientDevice(deviceId: try DeviceId("THISMAC"))])))
        let payload = AccountOperationPayload(DeleteDevicesOperation(devices: [old]))

        // Act
        let laggingEnd = try await lagging.sendToEnd(payload, through: AccountOperationKind<DeleteDevicesOperation>(context: lagging.context))
        let promptEnd = try await prompt.sendToEnd(payload, through: AccountOperationKind<DeleteDevicesOperation>(context: prompt.context))

        // Assert
        #expect(laggingEnd == .failed(.notConfirmed))
        #expect(lagging.sender.requests(.deleteDevices).count == 1)
        #expect(lagging.sender.requests(.getDevices).count == 1)
        #expect(promptEnd == .succeeded)
        #expect(TerminalReason.notConfirmed.jsonValue() == ["notConfirmed"])
    }

    /// A password change the server's own policy refuses with `M_WEAK_PASSWORD` fails with that code, which the
    /// change's typed failure names as `weakPassword`; every other end keeps the intent's terminal reason.
    @Test func serverWeakPasswordRefusalOfAPasswordChangeIsItsOwnFailure() async throws {
        // Arrange
        let fixture = try OperationKindFixture.make()
        fixture.sender.script(.changePassword, .failure(.rejected(.weakPassword, status: 400)))
        let kind = AccountOperationKind<ChangePasswordOperation>(context: fixture.context)
        let change = ChangePasswordOperation(newPassword: try StrongPassword("Correct-Horse-9"), otherSessions: .keep)
        let forbidden = TerminalReason.rejected(try ErrorCode("M_FORBIDDEN"))

        // Act
        let failure = await fixture.failure(of: AccountOperationPayload(change), through: kind)

        // Assert
        let weak = try ErrorCode("M_WEAK_PASSWORD")
        #expect(failure == .rejected(weak))
        #expect(kind.interpret(weak, at: .send) == .failure)
        #expect(PasswordChangeFailure(.rejected(weak)) == .weakPassword)
        #expect(PasswordChangeFailure(forbidden) == .ended(forbidden))
        #expect(PasswordChangeFailure(.gaveUp) == .ended(.gaveUp))
    }

    /// "Sign out everywhere" sends one `POST /logout/all` with the account's token and no stage, and succeeds on the
    /// response; it never parks.
    @Test func logoutAllSendsOneRequestAndSucceedsOnTheResponse() async throws {
        // Arrange
        let fixture = try OperationKindFixture.make()
        fixture.sender.script(.logoutAll, .value(JSONObject()))
        let kind = AccountOperationKind<LogoutAllOperation>(context: fixture.context)

        // Act
        let end = try await fixture.sendToEnd(AccountOperationPayload(LogoutAllOperation()), through: kind)

        // Assert
        #expect(end == .succeeded)
        #expect(fixture.sender.requests(.logoutAll).map(\.scope) == [fixture.context.scope])
        #expect(AccountOperationKind<LogoutAllOperation>.userParking == .never)
        #expect(LogoutAllOperation.kindID == IntentKindID("account.logoutAll"))
    }
}

/// A scripted server for driving one account operation's kind by hand, with no store: each response is decided by the
/// kind's pure `decide`, which is all its `record` does.
struct OperationKindFixture {
    /// The scripted server.
    let sender: ScriptedSender
    /// The operations' context.
    let context: OperationContext

    /// The binding of the specification's example, validated at `https://example.org`, whose token the fixture's identity
    /// session holds.
    static var specBinding: IdentityServerBinding {
        get throws {
            IdentityServerBinding(contact: ValidatedContact(sid: "abc123987", clientSecret: "d0nt-T3ll"), server: try IdentityServerURL(validating: "https://example.org"))
        }
    }

    /// An empty script for alice's account, whose stored server facts are `facts` (by default a legacy server that
    /// withholds nothing).
    static func make(facts: any StoredServerFactsSource = FixedServerFacts.legacyServer) throws -> OperationKindFixture {
        let sender = ScriptedSender()
        let context = OperationContext(
            sender: sender, account: try AccountKey("0123456789abcdef0123456789abcdef"), user: try UserId("@alice:example.org"),
            homeserver: try HomeserverURL(validating: "https://example.org"), facts: facts,
            identity: .session(try IdentityAccessDouble(server: "https://example.org", token: "abc123_OpaqueString")))
        return OperationKindFixture(sender: sender, context: context)
    }

    /// Runs `send` once and records its response: the payload the intent goes on with (a challenge stored in it).
    func send<Operation: AccountOperation>(
        _ payload: AccountOperationPayload<Operation>, through kind: AccountOperationKind<Operation>
    ) async throws -> AccountOperationPayload<Operation> {
        let response = try await kind.runRemote(.send, payload, trace: TraceID.random())
        let result = kind.decide(.send, response, payload)
        guard case .next(_, let next) = result else {
            throw OperationKindFixtureError.unexpected("send did not continue: \(result)")
        }
        return next
    }

    /// Runs `send` and then `confirm` as long as the kind asks, to the intent's end.
    func sendToEnd<Operation: AccountOperation>(
        _ payload: AccountOperationPayload<Operation>, through kind: AccountOperationKind<Operation>
    ) async throws -> DrivenEnd {
        var step = AccountOperationStep.send
        var current = payload
        for _ in 0..<4 {
            let response = try await kind.runRemote(step, current, trace: TraceID.random())
            switch kind.decide(step, response, current) {
            case .succeeded: return .succeeded
            case .next(.awaitAuthentication, _), .nextAfter, .park, .awaitObservation: return .waitsForUser
            case .failed(let reason): return .failed(reason)
            case .next(let next, let payload):
                step = next
                current = payload
            }
        }
        return .waitsForUser
    }

    /// The rejection `send` ends with.
    func failure<Operation: AccountOperation>(
        of payload: AccountOperationPayload<Operation>, through kind: AccountOperationKind<Operation>
    ) async -> RemoteFailure? {
        do throws(RemoteFailure) {
            _ = try await kind.runRemote(.send, payload, trace: TraceID.random())
            return nil
        } catch {
            return error
        }
    }

    /// The sheet's answer to the challenge `payload` waits with, applied as `account.provideInteractiveAuth`
    /// applies it.
    func answer<Operation: AccountOperation>(_ payload: AccountOperationPayload<Operation>, with answer: UIAAnswer) throws
        -> AccountOperationPayload<Operation>
    {
        guard case .awaitingUser(let challenge) = payload.authentication else {
            throw OperationKindFixtureError.unexpected("not waiting for the user: \(payload.authentication)")
        }
        guard case .reply(.submit(let attempt)) = InteractiveAuthPrompt(challenge: challenge, context: context.interactiveAuth).reply(to: answer) else {
            throw OperationKindFixtureError.unexpected("the prompt did not submit")
        }
        return payload.with(.submitting(attempt))
    }
}

/// How a hand-driven operation ended.
enum DrivenEnd: Equatable {
    /// The kind recorded success.
    case succeeded
    /// The kind waits for the user.
    case waitsForUser
    /// The kind failed for good.
    case failed(TerminalReason)
}

/// A step that did not do what the fixture expected.
enum OperationKindFixtureError: Error {
    /// What happened instead.
    case unexpected(String)
}
