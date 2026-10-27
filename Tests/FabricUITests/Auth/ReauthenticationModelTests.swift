import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import Synchronization
import Testing

@testable import FabricUI

/// A re-authentication backend whose answer the test scripts.
final class ScriptedReauthBackend: ReauthenticationBackend, Sendable {
    /// The scripted answer; it may wait at a gate.
    private let answer: @Sendable () async throws(ReauthFailure) -> ReauthOutcome
    /// The methods asked for, in order.
    private let asked = Mutex<[ReauthMethod]>([])

    /// A backend answering with `answer`.
    init(_ answer: @escaping @Sendable () async throws(ReauthFailure) -> ReauthOutcome) {
        self.answer = answer
    }

    /// The methods asked for so far.
    var methods: [ReauthMethod] {
        asked.withLock { $0 }
    }

    /// Records the method and answers.
    func reauthenticate(with method: ReauthMethod) async throws(ReauthFailure) -> ReauthOutcome {
        asked.withLock { $0.append(method) }
        return try await answer()
    }
}

/// `ReauthenticationModel`: every way a same-device re-authentication can end.
@MainActor
struct ReauthenticationModelTests {
    /// The methods the fixture server offers.
    private static let options = SignInOptions(
        AuthFixtures.legacyProfile([
            LoginFlow(type: .password),
            LoginFlow(type: .sso, identityProviders: [IdentityProvider(id: "github", name: UserText("GitHub"))]),
        ]))

    /// A generation of the resumed credentials.
    nonisolated private static let generation = try! CredentialGeneration(1)

    /// A password re-authentication that passes the continuity check resumes the session.
    @Test(.timeLimit(.minutes(1))) func passwordReauthenticationThatPassesContinuityResumesTheSession() async {
        // Arrange
        let backend = ScriptedReauthBackend { .resumed(Self.generation) }
        let model = ReauthenticationModel(backend: backend, options: Self.options)

        // Act
        model.reauthenticate(password: "secret")
        let state = await awaitState(of: model) { $0 != .choosing(nil) && $0 != .working }

        // Assert
        #expect(state == .resumed)
        #expect(backend.methods == [.password(Passphrase("secret"))])
    }

    /// On a server whose `m.login.sso` prefers OAuth (matrix.org's answers) the sheet re-authenticates only through OAuth:
    /// the password and single sign-on entry points send nothing and leave the methods shown, and OAuth runs (ES 1.4.5).
    @Test(.timeLimit(.minutes(1))) func serverThatPrefersOAuthReauthenticatesOnlyThroughOAuth() async throws {
        // Arrange
        let profile = try AuthFixtures.matrixOrgProfile()
        let options = SignInOptions(profile)
        let backend = ScriptedReauthBackend { .resumed(Self.generation) }
        let model = ReauthenticationModel(backend: backend, options: options)

        // Act
        model.reauthenticate(password: "secret")
        model.reauthenticate(singleSignOn: .homeserverChoice)
        let afterLegacy = model.state
        let legacyMethods = backend.methods
        model.reauthenticateWithOAuth()
        let state = await awaitState(of: model) { $0 != .choosing(nil) && $0 != .working }

        // Assert
        #expect(afterLegacy == .choosing(nil))
        #expect(legacyMethods.isEmpty)
        #expect(state == .resumed)
        #expect(backend.methods == [.oauth(try #require(options.oauth).metadata)])
    }

    /// A device the server dropped ends as replaced, with the old store kept.
    @Test(.timeLimit(.minutes(1))) func droppedDeviceEndsAsReplaced() async {
        // Arrange
        let backend = ScriptedReauthBackend { .deviceReplaced }
        let model = ReauthenticationModel(backend: backend, options: Self.options)

        // Act
        model.reauthenticate(singleSignOn: .provider(id: "github", name: UserText("GitHub")))
        let state = await awaitState(of: model) { $0 != .choosing(nil) && $0 != .working }

        // Assert
        #expect(state == .deviceReplaced)
        #expect(backend.methods == [.sso(.identityProvider("github"))])
    }

    /// Each failure returns to the methods with its own notice, and nothing is left running.
    @Test(.timeLimit(.minutes(1))) func everyFailureReturnsToTheMethodsWithItsNotice() async throws {
        // Arrange
        let other = try UserId("@bob:example.org")
        let failures: [ReauthFailure] = [
            .signIn(.wrongCredentials), .signIn(.cancelled), .oauth(.denied(.accessDenied)), .differentUser(other),
            .continuityUnchecked(.connectivity(.noPath)), .store(.busy), .registry(.store(.busy)), .stageChanged(.active),
        ]
        var ended: [ReauthState] = []

        // Act
        for failure in failures {
            let backend = ScriptedReauthBackend { () async throws(ReauthFailure) -> ReauthOutcome in throw failure }
            let model = ReauthenticationModel(backend: backend, options: Self.options)
            model.reauthenticate(password: "pw")
            await yieldUntil { model.runningTasks == 0 }
            ended.append(model.state)
        }

        // Assert
        #expect(
            ended == [
                .choosing(.signIn(.wrongCredentials)), .choosing(nil), .choosing(.signIn(.denied)), .choosing(.differentUser(other)),
                .choosing(.continuityUnchecked(.offline)), .choosing(.storeFailed), .choosing(.registryFailed), .choosing(.stageChanged),
            ])
    }

    /// An account that is no longer soft logged out needs nothing from the sheet.
    @Test(.timeLimit(.minutes(1))) func accountThatIsNoLongerSoftLoggedOutNeedsNothing() async {
        // Arrange
        let backend = ScriptedReauthBackend { () async throws(ReauthFailure) -> ReauthOutcome in throw .notSoftLoggedOut(.active) }
        let model = ReauthenticationModel(backend: backend, options: Self.options)

        // Act
        model.reauthenticate(password: "pw")
        let state = await awaitState(of: model) { $0 != .choosing(nil) && $0 != .working }

        // Assert
        #expect(state == .notNeeded)
    }

    /// Cancelling returns to the methods, and the late answer of the cancelled attempt is discarded.
    @Test(.timeLimit(.minutes(1))) func lateAnswerOfACancelledAttemptIsDiscarded() async {
        // Arrange
        let release = Gate()
        let backend = ScriptedReauthBackend {
            await release.wait()
            return .resumed(Self.generation)
        }
        let model = ReauthenticationModel(backend: backend, options: Self.options)
        model.reauthenticate(password: "pw")
        _ = await awaitState(of: model) { $0 == .working }

        // Act
        model.cancel()
        await release.open()
        await yieldUntil { model.discardedResults >= 1 }

        // Assert
        #expect(model.state == .choosing(nil))
    }

    /// OAuth cannot be started on a server that offers none.
    @Test func oauthOnAServerWithoutItStartsNothing() {
        // Arrange
        let backend = ScriptedReauthBackend { .resumed(Self.generation) }
        let model = ReauthenticationModel(backend: backend, options: Self.options)

        // Act
        model.reauthenticateWithOAuth()

        // Assert
        #expect(model.state == .choosing(nil))
        #expect(backend.methods.isEmpty)
    }
}
