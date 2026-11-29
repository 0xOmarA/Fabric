import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricStore
import Synchronization
import Testing

@testable import FabricUI

/// A re-authentication backend whose answer the test scripts.
final class ScriptedReauthBackend: ReauthenticationBackend, Sendable {
    /// The scripted answer, told the observer it may report checking through; it may wait at a gate.
    private let answer: @Sendable (any SignInFinishObserver) async throws(ReauthFailure) -> ReauthOutcome
    /// The methods asked for, in order.
    private let asked = Mutex<[ReauthMethod]>([])

    /// A backend answering with `answer`.
    init(_ answer: @escaping @Sendable () async throws(ReauthFailure) -> ReauthOutcome) {
        self.answer = { _ async throws(ReauthFailure) in try await answer() }
    }

    /// A backend answering with `answer`, which reports through the observer it is given.
    init(watching answer: @escaping @Sendable (any SignInFinishObserver) async throws(ReauthFailure) -> ReauthOutcome) {
        self.answer = answer
    }

    /// The methods asked for so far.
    var methods: [ReauthMethod] {
        asked.withLock { $0 }
    }

    /// Records the method and answers.
    func reauthenticate(with method: ReauthMethod, observer: any SignInFinishObserver) async throws(ReauthFailure) -> ReauthOutcome {
        asked.withLock { $0.append(method) }
        return try await answer(observer)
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
    @Test func passwordReauthenticationThatPassesContinuityResumesTheSession() async {
        // Arrange
        let backend = ScriptedReauthBackend { .resumed(Self.generation) }
        let model = ReauthenticationModel(backend: backend, options: Self.options)

        // Act
        model.reauthenticate(password: "secret")
        await model.settled()
        let state = model.state

        // Assert
        #expect(state == .resumed)
        #expect(backend.methods == [.password(Passphrase("secret"))])
    }

    /// On a server whose `m.login.sso` prefers OAuth (matrix.org's answers) the sheet re-authenticates only through OAuth:
    /// the password and single sign-on entry points send nothing and leave the methods shown, and OAuth runs (ES 1.4.5).
    @Test func serverThatPrefersOAuthReauthenticatesOnlyThroughOAuth() async throws {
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
        await model.settled()
        let state = model.state

        // Assert
        #expect(afterLegacy == .choosing(nil))
        #expect(legacyMethods.isEmpty)
        #expect(state == .resumed)
        #expect(backend.methods == [.oauth(try #require(options.oauth).metadata)])
    }

    /// A device the server dropped ends as replaced, with the old store kept.
    @Test func droppedDeviceEndsAsReplaced() async {
        // Arrange
        let backend = ScriptedReauthBackend { .deviceReplaced }
        let model = ReauthenticationModel(backend: backend, options: Self.options)

        // Act
        model.reauthenticate(singleSignOn: .provider(id: "github", name: UserText("GitHub")))
        await model.settled()
        let state = model.state

        // Assert
        #expect(state == .deviceReplaced)
        #expect(backend.methods == [.sso(.identityProvider("github"))])
    }

    /// Each failure returns to the methods with its own notice, and nothing is left running.
    @Test func everyFailureReturnsToTheMethodsWithItsNotice() async throws {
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
            await model.settled()
            ended.append(model.state)
        }

        // Assert
        #expect(
            ended == [
                .choosing(.signIn(.wrongCredentials)), .choosing(nil), .choosing(.signIn(.declined)), .choosing(.differentUser(other)),
                .choosing(.continuityUnchecked(.offline)), .choosing(.storeFailed), .choosing(.registryFailed), .choosing(.stageChanged),
            ])
    }

    /// An account that is no longer soft logged out needs nothing from the sheet.
    @Test func accountThatIsNoLongerSoftLoggedOutNeedsNothing() async {
        // Arrange
        let backend = ScriptedReauthBackend { () async throws(ReauthFailure) -> ReauthOutcome in throw .notSoftLoggedOut(.active) }
        let model = ReauthenticationModel(backend: backend, options: Self.options)

        // Act
        model.reauthenticate(password: "pw")
        await model.settled()
        let state = model.state

        // Assert
        #expect(state == .notNeeded)
    }

    /// Cancelling returns to the methods, and the late answer of the cancelled attempt is discarded.
    @Test func lateAnswerOfACancelledAttemptIsDiscarded() async {
        // Arrange
        let release = Gate()
        let backend = ScriptedReauthBackend {
            await release.wait()
            return .resumed(Self.generation)
        }
        let model = ReauthenticationModel(backend: backend, options: Self.options)
        model.reauthenticate(password: "pw")
        await model.awaitHeld(at: release)
        let working = model.state

        // Act
        model.cancel()
        release.open()
        await model.settled()

        // Assert
        #expect(working == .working)
        #expect(model.state == .choosing(nil))
        #expect(model.discardedResults == 1)
        #expect(model.runningTasks == 0)
    }

    /// Sign In Again through single sign-on whose login token the server refuses says the browser sign-in took too long
    /// (audit test-strength-3, B18), while the same refusal of a typed password still says the password is wrong.
    @Test func aRefusedSingleSignOnTokenSaysTheSignInTookTooLong() async {
        // Arrange
        let refusing: @Sendable () async throws(ReauthFailure) -> ReauthOutcome = { () async throws(ReauthFailure) -> ReauthOutcome in
            throw .signIn(.wrongCredentials)
        }
        let sso = ReauthenticationModel(backend: ScriptedReauthBackend(refusing), options: Self.options)
        let password = ReauthenticationModel(backend: ScriptedReauthBackend(refusing), options: Self.options)

        // Act
        sso.reauthenticate(singleSignOn: .provider(id: "github", name: UserText("GitHub")))
        password.reauthenticate(password: "pw")
        await sso.settled()
        await password.settled()

        // Assert
        #expect(sso.state == ReauthState.choosing(.signIn(.browserSignInExpired)))
        #expect(password.state == ReauthState.choosing(.signIn(.wrongCredentials)))
    }

    /// While the device is checked the sheet says so ("Checking that this is still your Mac's session…"), and while the
    /// check waits to go again it says the server could not be reached; Cancel still works then, and returns to the
    /// methods with no notice.
    @Test func checkingTheDeviceIsShownAndCancelStopsIt() async {
        // Arrange
        let checking = Gate()
        let retrying = Gate()
        let backend = ScriptedReauthBackend(watching: { observer async throws(ReauthFailure) -> ReauthOutcome in
            await observer.finishing(.finishing)
            await checking.wait()
            await observer.finishing(.retrying)
            await retrying.wait()
            throw .continuityUnchecked(.cancelled)
        })
        let model = ReauthenticationModel(backend: backend, options: Self.options)
        let server = SetupServer(name: "example.org")
        let context = SetupContext(serverName: "example.org", values: [:])
        model.reauthenticate(password: "pw")

        // Act
        await model.awaitHeld(at: checking)
        let first = model.state
        let firstLines = SetupReauthPages.page(first, options: Self.options, server: server, context: context, attempt: .password, account: "@noor:example.org").parts
            .compactMap(Self.status(of:))
        checking.open()
        await model.awaitHeld(at: retrying)
        let second = model.state
        let secondLines = SetupReauthPages.page(second, options: Self.options, server: server, context: context, attempt: .password, account: "@noor:example.org").parts
            .compactMap(Self.status(of:))
        model.cancel()
        let cancelled = model.state
        retrying.open()
        await model.settled()

        // Assert
        #expect(first == .checking(.finishing))
        #expect(firstLines == [SetupCopy.checkingDevice])
        #expect(second == .checking(.retrying))
        #expect(secondLines == ["Couldn't reach example.org. Trying again…"])
        #expect(cancelled == .choosing(nil))
        #expect(model.state == .choosing(nil))
        #expect(model.discardedResults == 1)
    }

    /// The status line a page part shows, if it is one.
    nonisolated private static func status(of part: SetupPart) -> String? {
        if case .notice(.status(let line)) = part { line } else { nil }
    }

    /// OAuth cannot be started on a server that offers none.
    @Test func oauthOnAServerWithoutItStartsNothing() async {
        // Arrange
        let backend = ScriptedReauthBackend { .resumed(Self.generation) }
        let model = ReauthenticationModel(backend: backend, options: Self.options)

        // Act
        model.reauthenticateWithOAuth()
        await model.settled()

        // Assert
        #expect(model.state == .choosing(nil))
        #expect(backend.methods.isEmpty)
    }
}
