import FabricAPI
import FabricAccount
import FabricCore
import Synchronization
import Testing

@testable import FabricUI

/// `RegistrationModel`: local checks, the availability check, the registration through the UIA sheet, and every end.
@MainActor
struct RegistrationModelTests {
    /// The account the successful scenarios create.
    private static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// A password that meets every requirement of the strength rule.
    private static let password = "Correct-Horse-9"

    /// A form over `script` with the sheet it routes stages to.
    private static func harness(_ script: ScriptedSignInBackend.Script, completion: ScriptedAccountCompletion? = nil) -> RegistrationHarness {
        let backend = ScriptedSignInBackend(script)
        let accounts = completion ?? ScriptedAccountCompletion(.success(account))
        let stages = UIAStageModel()
        let model = RegistrationModel(
            backend: backend, accounts: accounts, homeserver: AuthFixtures.homeserver, stages: stages, deviceName: "Fabric")
        return RegistrationHarness(model: model, backend: backend, accounts: accounts, stages: stages)
    }

    /// Local mistakes are named without any request.
    @Test func localMistakesAreNamedWithoutARequest() {
        // Arrange
        let harness = Self.harness(ScriptedSignInBackend.Script())
        var seen: [RegistrationFormState] = []

        // Act
        for (name, password, confirmation) in [("  ", Self.password, Self.password), ("ada", "", ""), ("ada", Self.password, "other")] {
            harness.model.register(username: name, password: password, confirmation: confirmation)
            seen.append(harness.model.state)
        }

        // Assert
        #expect(seen == [.filling(.nameEmpty), .filling(.passwordEmpty), .filling(.passwordsDiffer)])
        #expect(harness.backend.calls.isEmpty)
    }

    /// A password missing any requirement of the strength rule is refused with exactly the missing parts named, and
    /// nothing leaves: neither the availability check nor the registration. The shortest password meeting all of them
    /// goes on to the server.
    @Test(.timeLimit(.minutes(1))) func weakPasswordIsRefusedBeforeAnyRequest() async {
        // Arrange
        let weak: [(String, [PasswordRequirement])] = [
            ("abcdefg1!", [.uppercaseLetter]), ("Abcdefgh!", [.digit]), ("Abcdefg1", [.symbol]), ("Ab1!xyz", [.minimumLength]),
            ("abc", [.minimumLength, .uppercaseLetter, .digit, .symbol]),
        ]
        let refusing = weak.map { _ in Self.harness(ScriptedSignInBackend.Script()) }
        let accepting = Self.harness(ScriptedSignInBackend.Script())

        // Act
        for ((password, _), harness) in zip(weak, refusing) {
            harness.model.register(username: "ada", password: password, confirmation: password)
        }
        accepting.model.register(username: "ada", password: "Abcdef1!", confirmation: "Abcdef1!")
        let accepted = await awaitState(of: accepting.model) { $0 == .filling(nil) }

        // Assert
        #expect(refusing.map(\.model.state) == weak.map { .filling(.passwordWeak(PasswordShortfall($0.1)!)) })
        #expect(refusing.allSatisfy { $0.backend.calls.isEmpty })
        #expect(accepted == .filling(nil))
        #expect(accepting.backend.calls == [.availability("ada"), .register("ada")])
    }

    /// The server's own policy can still refuse a password the rule accepts (`M_WEAK_PASSWORD`): the form comes back
    /// with the weak-password notice, not a generic refusal, and can be submitted again.
    @Test(.timeLimit(.minutes(1))) func serverWeakPasswordReturnsToTheFormWithItsProblem() async {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.register = { (_: any UIAResponder) async throws(SignInFailure) -> SignedInSession in throw .weakPassword }
        let harness = Self.harness(script)

        // Act
        harness.model.register(username: "ada", password: Self.password, confirmation: Self.password)
        let state = await awaitState(of: harness.model) { if case .filling(.some) = $0 { true } else { false } }

        // Assert
        #expect(state == .filling(.failed(.weakPassword)))
        #expect(harness.backend.calls == [.availability("ada"), .register("ada")])
    }

    /// A taken or invalid name stops before the registration is sent.
    @Test(.timeLimit(.minutes(1))) func takenAndInvalidNamesStopBeforeRegistering() async {
        // Arrange
        var taken = ScriptedSignInBackend.Script()
        taken.availability = { () async throws(NetworkFailure) -> Bool in throw .rejected(.userInUse, status: 400) }
        var invalid = ScriptedSignInBackend.Script()
        invalid.availability = { () async throws(NetworkFailure) -> Bool in throw .rejected(.invalidUsername, status: 400) }
        let first = Self.harness(taken)
        let second = Self.harness(invalid)

        // Act
        first.model.register(username: "ada", password: Self.password, confirmation: Self.password)
        second.model.register(username: "A da", password: Self.password, confirmation: Self.password)
        let firstEnd = await awaitState(of: first.model) { $0 != .checkingName && $0 != .filling(nil) }
        let secondEnd = await awaitState(of: second.model) { $0 != .checkingName && $0 != .filling(nil) }

        // Assert
        #expect(firstEnd == .filling(.nameTaken))
        #expect(secondEnd == .filling(.nameInvalid))
        #expect(first.backend.calls == [.availability("ada")])
        #expect(second.backend.calls == [.availability("A da")])
    }

    /// A failed availability check names the connection problem and keeps the form.
    @Test(.timeLimit(.minutes(1))) func offlineAvailabilityCheckNamesTheConnectionProblem() async {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.availability = { () async throws(NetworkFailure) -> Bool in throw .connectivity(.noPath) }
        let harness = Self.harness(script)

        // Act
        harness.model.register(username: "ada", password: Self.password, confirmation: Self.password)
        let state = await awaitState(of: harness.model) { $0 != .checkingName && $0 != .filling(nil) }

        // Assert
        #expect(state == .filling(.connection(.offline)))
    }

    /// A free name registers through the shared stage sheet and creates the account.
    @Test(.timeLimit(.minutes(1))) func freeNameRegistersThroughTheStageSheetAndCreatesTheAccount() async throws {
        // Arrange
        let session = try AuthFixtures.session(user: "@ada:example.org")
        let stage = UIAStageRequest(session: nil, step: .collectRegistrationToken, previousAttempt: .none)
        var script = ScriptedSignInBackend.Script()
        script.register = { (responder: any UIAResponder) async throws(SignInFailure) -> SignedInSession in
            guard case .registrationToken("invite-7") = await responder.respond(to: stage) else {
                throw .interactiveAuthentication(.cancelledByUser)
            }
            return session
        }
        let harness = Self.harness(script)

        // Act
        harness.model.register(username: "ada", password: Self.password, confirmation: Self.password)
        _ = await awaitState(of: harness.stages) { $0 == .asking(stage) }
        harness.stages.submitRegistrationToken("invite-7")
        let state = await awaitState(of: harness.model) { if case .completed = $0 { true } else { false } }

        // Assert
        #expect(state == .completed(Self.account))
        #expect(harness.accounts.sessions == [session])
        #expect(harness.backend.calls == [.availability("ada"), .register("ada"), .tokenValidity("invite-7")])
    }

    /// A registration token the server's validity check calls invalid is asked for again with the rejection shown,
    /// and only the valid one reaches the registration's stage, so a typo costs no UIA attempt.
    @Test(.timeLimit(.minutes(1))) func invalidRegistrationTokenIsAskedAgainBeforeItReachesTheServer() async throws {
        // Arrange
        let session = try AuthFixtures.session(user: "@ada:example.org")
        let stage = UIAStageRequest(session: nil, step: .collectRegistrationToken, previousAttempt: .none)
        let reasked = UIAStageRequest(session: nil, step: .collectRegistrationToken, previousAttempt: .rejected(.forbidden))
        let delivered = Mutex<[String]>([])
        var script = ScriptedSignInBackend.Script()
        script.tokenValidity = { (token: String) async throws(NetworkFailure) -> Bool in token == "invite-7" }
        script.register = { (responder: any UIAResponder) async throws(SignInFailure) -> SignedInSession in
            guard case .registrationToken(let token) = await responder.respond(to: stage) else {
                throw .interactiveAuthentication(.cancelledByUser)
            }
            delivered.withLock { $0.append(token) }
            return session
        }
        let harness = Self.harness(script)
        harness.model.register(username: "ada", password: Self.password, confirmation: Self.password)
        _ = await awaitState(of: harness.stages) { $0 == .asking(stage) }

        // Act
        harness.stages.submitRegistrationToken("invite-6")
        let second = await awaitState(of: harness.stages) { $0 == .asking(reasked) }
        harness.stages.submitRegistrationToken("invite-7")
        let state = await awaitState(of: harness.model) { if case .completed = $0 { true } else { false } }

        // Assert
        #expect(second == .asking(reasked))
        #expect(state == .completed(Self.account))
        #expect(delivered.withLock { $0 } == ["invite-7"])
        #expect(
            harness.backend.calls == [.availability("ada"), .register("ada"), .tokenValidity("invite-6"), .tokenValidity("invite-7")])
    }

    /// When the validity check cannot answer, the token goes to the server unchanged: the registration's own stage
    /// decides, so an offline check or a server without the endpoint never blocks sign-up.
    @Test(.timeLimit(.minutes(1))) func failedValidityCheckSendsTheTokenToTheServer() async throws {
        // Arrange
        let session = try AuthFixtures.session(user: "@ada:example.org")
        let stage = UIAStageRequest(session: nil, step: .collectRegistrationToken, previousAttempt: .none)
        let delivered = Mutex<[String]>([])
        var script = ScriptedSignInBackend.Script()
        script.tokenValidity = { (_: String) async throws(NetworkFailure) -> Bool in throw .rejected(.unrecognized, status: 404) }
        script.register = { (responder: any UIAResponder) async throws(SignInFailure) -> SignedInSession in
            guard case .registrationToken(let token) = await responder.respond(to: stage) else {
                throw .interactiveAuthentication(.cancelledByUser)
            }
            delivered.withLock { $0.append(token) }
            return session
        }
        let harness = Self.harness(script)
        harness.model.register(username: "ada", password: Self.password, confirmation: Self.password)
        _ = await awaitState(of: harness.stages) { $0 == .asking(stage) }

        // Act
        harness.stages.submitRegistrationToken("invite-9")
        let state = await awaitState(of: harness.model) { if case .completed = $0 { true } else { false } }

        // Assert
        #expect(state == .completed(Self.account))
        #expect(delivered.withLock { $0 } == ["invite-9"])
    }

    /// Cancelling a stage ends the registration back at the form without a notice.
    @Test(.timeLimit(.minutes(1))) func cancellingAStageReturnsToTheFormWithoutANotice() async {
        // Arrange
        let stage = UIAStageRequest(session: nil, step: .collectRegistrationToken, previousAttempt: .none)
        var script = ScriptedSignInBackend.Script()
        script.register = { (responder: any UIAResponder) async throws(SignInFailure) -> SignedInSession in
            _ = await responder.respond(to: stage)
            throw .interactiveAuthentication(.cancelledByUser)
        }
        let harness = Self.harness(script)
        harness.model.register(username: "ada", password: Self.password, confirmation: Self.password)
        _ = await awaitState(of: harness.stages) { $0 == .asking(stage) }

        // Act
        harness.stages.cancel()
        let state = await awaitState(of: harness.model) { $0 == .filling(nil) }

        // Assert
        #expect(state == .filling(nil))
        #expect(harness.accounts.sessions.isEmpty)
    }

    /// A server error during registration is named, and the form can be submitted again.
    @Test(.timeLimit(.minutes(1))) func serverErrorDuringRegistrationIsNamedAndTheFormStaysOpen() async {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.register = { (_: any UIAResponder) async throws(SignInFailure) -> SignedInSession in throw .network(.serverUnavailable(status: 502)) }
        let harness = Self.harness(script)

        // Act
        harness.model.register(username: "ada", password: Self.password, confirmation: Self.password)
        let state = await awaitState(of: harness.model) { if case .filling(.some) = $0 { true } else { false } }

        // Assert
        #expect(state == .filling(.failed(.connection(.serverUnavailable))))
    }

    /// An account that cannot be created locally is reported after the server accepted.
    @Test(.timeLimit(.minutes(1))) func accountCreationFailureAfterRegistrationIsReported() async throws {
        // Arrange
        let session = try AuthFixtures.session()
        var script = ScriptedSignInBackend.Script()
        script.register = { _ in session }
        let harness = Self.harness(script, completion: ScriptedAccountCompletion(.failure(.identifiers)))

        // Act
        harness.model.register(username: "ada", password: Self.password, confirmation: Self.password)
        let state = await awaitState(of: harness.model) { if case .filling(.some) = $0 { true } else { false } }

        // Assert
        #expect(state == .filling(.failed(.accountNotCreated(.identifiers))))
    }

    /// Cancelling during the name check ends at the plain form: the cancelled check shows no connection problem.
    @Test(.timeLimit(.minutes(1))) func cancellingTheNameCheckShowsNoNoticeAndNeverRegisters() async {
        // Arrange
        let release = Gate()
        var script = ScriptedSignInBackend.Script()
        script.availability = { () async throws(NetworkFailure) -> Bool in
            await release.wait()
            throw .cancelled
        }
        let harness = Self.harness(script)
        harness.model.register(username: "ada", password: Self.password, confirmation: Self.password)
        _ = await awaitState(of: harness.model) { $0 == .checkingName }
        await yieldUntil { harness.backend.calls == [.availability("ada")] }

        // Act
        harness.model.cancel()
        await release.open()
        await yieldUntil { harness.model.discardedResults >= 1 }

        // Assert
        #expect(harness.model.state == .filling(nil))
        #expect(harness.model.discardedResults == 1)
        #expect(harness.backend.calls == [.availability("ada")])
    }

    /// A "name is free" answer that arrives after the cancel does not start the registration behind the user's back.
    @Test(.timeLimit(.minutes(1))) func lateFreeNameAnswerAfterCancelDoesNotRegister() async {
        // Arrange
        let release = Gate()
        var script = ScriptedSignInBackend.Script()
        script.availability = {
            await release.wait()
            return true
        }
        let harness = Self.harness(script)
        harness.model.register(username: "ada", password: Self.password, confirmation: Self.password)
        _ = await awaitState(of: harness.model) { $0 == .checkingName }
        await yieldUntil { harness.backend.calls == [.availability("ada")] }

        // Act
        harness.model.cancel()
        await release.open()
        await yieldUntil { harness.model.discardedResults >= 1 }

        // Assert
        #expect(harness.model.state == .filling(nil))
        #expect(harness.backend.calls == [.availability("ada")])
    }

    /// A late result of a cancelled attempt does not touch the attempt submitted after the cancel.
    @Test(.timeLimit(.minutes(1))) func resubmittingAfterACancelIgnoresTheFirstAttemptsLateResult() async throws {
        // Arrange
        let session = try AuthFixtures.session()
        let firstCheck = Gate()
        let secondRegistration = Gate()
        let checks = Mutex(0)
        var script = ScriptedSignInBackend.Script()
        script.availability = { () async throws(NetworkFailure) -> Bool in
            if checks.withLock({ $0 += 1; return $0 }) == 1 {
                await firstCheck.wait()
                throw .cancelled
            }
            return true
        }
        script.register = { _ in
            await secondRegistration.wait()
            return session
        }
        let harness = Self.harness(script)
        harness.model.register(username: "ada", password: Self.password, confirmation: Self.password)
        _ = await awaitState(of: harness.model) { $0 == .checkingName }
        await yieldUntil { harness.backend.calls == [.availability("ada")] }
        harness.model.cancel()
        harness.model.register(username: "ada", password: Self.password, confirmation: Self.password)
        _ = await awaitState(of: harness.model) { $0 == .registering }
        await yieldUntil { harness.backend.calls.contains(.register("ada")) }

        // Act
        await firstCheck.open()
        await yieldUntil { harness.model.discardedResults == 1 }
        let afterLateResult = harness.model.state
        await secondRegistration.open()
        let end = await awaitState(of: harness.model) { if case .completed = $0 { true } else { false } }

        // Assert
        #expect(afterLateResult == .registering)
        #expect(end == .completed(Self.account))
        #expect(harness.accounts.sessions == [session])
    }

    /// A session that arrives after the user cancelled still becomes an account, so no device is orphaned.
    @Test(.timeLimit(.minutes(1))) func sessionArrivingAfterCancelStillBecomesAnAccount() async throws {
        // Arrange
        let session = try AuthFixtures.session()
        let release = Gate()
        var script = ScriptedSignInBackend.Script()
        script.register = { _ in
            await release.wait()
            return session
        }
        let harness = Self.harness(script)
        harness.model.register(username: "ada", password: Self.password, confirmation: Self.password)
        _ = await awaitState(of: harness.model) { $0 == .registering }
        await yieldUntil { harness.backend.calls.contains(.register("ada")) }
        harness.model.cancel()

        // Act
        await release.open()
        let state = await awaitState(of: harness.model) { if case .completed = $0 { true } else { false } }

        // Assert
        #expect(state == .completed(Self.account))
        #expect(harness.accounts.sessions == [session])
    }

    /// Once the server issued a session, cancelling does nothing: the account is created and becomes the result.
    @Test(.timeLimit(.minutes(1))) func cancellingWhileTheAccountIsCreatedIsRefused() async throws {
        // Arrange
        let session = try AuthFixtures.session()
        let hold = Gate()
        var script = ScriptedSignInBackend.Script()
        script.register = { _ in session }
        let harness = Self.harness(script, completion: ScriptedAccountCompletion(.success(Self.account), holdingAt: hold))
        harness.model.register(username: "ada", password: Self.password, confirmation: Self.password)
        _ = await awaitState(of: harness.model) { $0 == .creatingAccount }
        await yieldUntil { harness.accounts.sessions.count == 1 }

        // Act
        harness.model.cancel()
        let duringCreation = harness.model.state
        await hold.open()
        let state = await awaitState(of: harness.model) { if case .completed = $0 { true } else { false } }

        // Assert
        #expect(duringCreation == .creatingAccount)
        #expect(state == .completed(Self.account))
        #expect(harness.accounts.sessions == [session])
    }
}

/// A form with the scripted backend, the account completion and the stage sheet it runs against.
@MainActor
private struct RegistrationHarness {
    /// The model under test.
    let model: RegistrationModel
    /// What the model asked the backend.
    let backend: ScriptedSignInBackend
    /// The sessions the model completed.
    let accounts: ScriptedAccountCompletion
    /// The sheet that answers the stages.
    let stages: UIAStageModel
}
