import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Registration's `m.login.terms` stage in the composed app (ES 1.4.3, 1.4.5; DESIGN 3.22.12): the window's
/// registration form over the production executor, the process's coordinator and the shared stage sheet. Policies are
/// accepted one tick each and answered once all are ticked, an empty `policies` object is answered without a page, and
/// invalid parameters stop the registration with the terms notice.
///
/// Weaker oracle for the server: the wire answers as a homeserver would (the scene has no network).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RegistrationTermsCompositionTests {
    /// The registration form of the composed app over a server whose `/register` asks for two `m.login.terms`
    /// policies: Continue with one policy ticked sends nothing, and once both are ticked the next `/register` carries
    /// an `auth` of exactly the stage type and the session (`m.login.terms`: "an `auth` dict with just the `type`
    /// and `session`"), after which the account is created and shown.
    ///
    /// Weaker oracle for the server: the wire answers as a homeserver would (the scene has no network).
    @Test func registrationTermsAreSubmittedOnlyOnceEveryPolicyIsTicked() async throws {
        // Arrange
        let scene = try AppScene()
        Self.scriptRegistration(on: scene.transport, terms: Self.twoPolicies)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)
        let stages = try await Self.registrationStages(of: signIn, in: scene)

        // Act
        stages.setAccepted("privacy_policy", true)
        stages.acceptTerms()
        let earlyState = stages.state
        let earlyRequests = scene.transport.count(.post, Self.registerPath) - 1
        scene.transport.answer(
            .post, Self.registerPath, status: 200, body: #"{"user_id":"@me:fabric.test","access_token":"issued-token","device_id":"NEWDEVICE"}"#)
        stages.setAccepted("terms_of_service", true)
        stages.acceptTerms()
        await scene.settle { composition.window?.session != nil || signIn.registration.map { Self.hasFailed($0.state) } == true }
        let shown = composition.window?.session?.surface.account
        let sent = try scene.transport.requests(.post, Self.registerPath).map { try Self.object($0.body) }
        let bodies = sent.dropFirst()
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(sent.first == [:])
        #expect(Self.isAcceptingTerms(earlyState), "\(earlyState)")
        #expect(earlyRequests == 1)
        #expect(bodies.count == 2)
        #expect(bodies.first.map { $0["auth"] == nil } == true)
        guard case .object(let auth)? = bodies.last?["auth"] else {
            Issue.record("the second /register carried no auth object")
            return
        }
        #expect(Set(auth.members.map(\.key)) == ["type", "session"])
        #expect(auth["type"] == "m.login.terms")
        #expect(auth["session"] == "terms-session")
        #expect(shown?.userId == AppScene.me)
        #expect(end == .quit)
    }

    /// Registration on a server whose terms policy has no `version` stops with the terms notice in the composed app:
    /// the sheet never shows the stage and no `/register` goes out after the challenge (`m.login.terms`: "registration
    /// should stop with an error presented to the user").
    ///
    /// Weaker oracle for the server: the wire answers as a homeserver would (the scene has no network).
    @Test func registrationWithInvalidTermsStopsWithTheTermsNotice() async throws {
        // Arrange
        let scene = try AppScene()
        Self.scriptRegistration(on: scene.transport, terms: Self.versionlessPolicy)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)
        signIn.model.submitServer(SignInCompositionTests.server)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        signIn.model.requestRegistration()
        await scene.settle { signIn.registration != nil || !SignInCompositionTests.asksForRegistration(signIn.model.state) }
        let form = try #require(signIn.registration)

        // Act
        form.register(username: "me", password: "Correct-Horse-9", confirmation: "Correct-Horse-9")
        await scene.settle { Self.hasFailed(form.state) || form.stages.state != .idle }
        let ended = form.state
        let stagesShown = form.stages.state
        let requests = scene.transport.count(.post, Self.registerPath) - 1
        let end = await scene.quit(composition, run: run)

        // Assert
        let notice = SignInNotice.registrationAbandoned(.invalidParameters(.terms(.policy(id: "tos", .versionMissing))))
        #expect(ended == .filling(.failed(notice)))
        #expect(stagesShown == .idle)
        #expect(requests == 1)
        #expect(end == .quit)
    }

    /// The path of `POST /register`.
    static let registerPath = "/_matrix/client/v3/register"

    /// Terms of two policies, each with an English translation.
    static let twoPolicies = [
        #"{"policies":{"privacy_policy":{"version":"1.2","en":{"name":"Privacy Policy","url":"https://offline.invalid/privacy"}},"#,
        #""terms_of_service":{"version":"2.0","en":{"name":"Terms of Service","url":"https://offline.invalid/tos"}}}}"#,
    ].joined()

    /// Terms whose one policy has no `version`.
    static let versionlessPolicy = #"{"policies":{"tos":{"en":{"name":"Terms","url":"https://offline.invalid/tos"}}}}"#

    /// Scripts a password-only homeserver whose names are free and whose `POST /register` answers with a challenge of
    /// the one flow `[m.login.terms]` in session `terms-session`, with `terms` as the stage's parameters. The methods
    /// page's registration probe (`{}`) is the first `POST /register` and gets the same challenge, which opens Create
    /// Account…; the counts below leave it out.
    static func scriptRegistration(on transport: CountingTransport, terms: String) {
        SignInCompositionTests.scriptHomeserver(on: transport, flows: #"[{"type":"m.login.password"}]"#)
        transport.answer(.get, "/_matrix/client/v3/register/available", status: 200, body: #"{"available":true}"#)
        transport.answer(.post, registerPath, status: 401, body: challenge(terms: terms))
    }

    /// Opens the registration form of `signIn`, submits it and returns its stage sheet once the terms stage shows.
    static func registrationStages(of signIn: SignInSurface, in scene: AppScene) async throws -> UIAStageModel {
        signIn.model.submitServer(SignInCompositionTests.server)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        signIn.model.requestRegistration()
        await scene.settle { signIn.registration != nil || !SignInCompositionTests.asksForRegistration(signIn.model.state) }
        let form = try #require(signIn.registration)
        form.register(username: "me", password: "Correct-Horse-9", confirmation: "Correct-Horse-9")
        await scene.settle { isAcceptingTerms(form.stages.state) || (form.state != .checkingName && form.state != .registering) }
        return form.stages
    }

    /// Whether the sheet shows the terms stage.
    static func isAcceptingTerms(_ state: UIAStageState) -> Bool {
        if case .acceptingTerms = state {
            return true
        }
        return false
    }

    /// The JSON object of a request body.
    static func object(_ body: [UInt8]) throws -> JSONObject {
        guard case .object(let object) = try JSONDocument.parse(body).root.value() else {
            throw RequestBodyNotAnObject()
        }
        return object
    }

    /// A `/register` challenge whose `policies` object is empty is answered once with `m.login.terms` and the session,
    /// and nothing else, without a page: the sheet never shows a stage, and the account is created and shown. The
    /// challenge is scripted twice, once for the methods page's registration probe and once for the form.
    @Test func registrationWithEmptyTermsSubmitsTheStageOnceWithNoPage() async throws {
        // Arrange
        let scene = try AppScene()
        Self.scriptRegistration(on: scene.transport, terms: #"{"policies":{}}"#)
        scene.transport.answer(.post, Self.registerPath, status: 200, body: Self.created)
        scene.transport.answerOnce(.post, Self.registerPath, status: 401, body: Self.challenge(terms: #"{"policies":{}}"#))
        scene.transport.answerOnce(.post, Self.registerPath, status: 401, body: Self.challenge(terms: #"{"policies":{}}"#))
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)
        let form = try await Self.registrationForm(of: signIn, in: scene)

        // Act
        form.register(username: "me", password: "Correct-Horse-9", confirmation: "Correct-Horse-9")
        await scene.settle { composition.window?.session != nil || form.stages.state != .idle || Self.hasFailed(form.state) }
        let sheet = form.stages.state
        let shown = composition.window?.session?.surface.account
        let bodies = try scene.transport.requests(.post, Self.registerPath).map { try Self.object($0.body) }.dropFirst()
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(sheet == .idle)
        #expect(bodies.count == 2)
        #expect(bodies.first.map { $0["auth"] == nil } == true)
        #expect(bodies.last?["auth"] == ["type": "m.login.terms", "session": "terms-session"])
        #expect(shown?.userId == AppScene.me)
        #expect(end == .quit)
    }

    /// Terms without a `policies` key stay invalid: the registration stops with the terms notice, the sheet never shows
    /// the stage, and no `/register` goes out after the challenge.
    @Test func registrationWithoutAPoliciesKeyStopsWithTheTermsNotice() async throws {
        // Arrange
        let scene = try AppScene()
        Self.scriptRegistration(on: scene.transport, terms: "{}")
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)
        let form = try await Self.registrationForm(of: signIn, in: scene)

        // Act
        form.register(username: "me", password: "Correct-Horse-9", confirmation: "Correct-Horse-9")
        await scene.settle { Self.hasFailed(form.state) || form.stages.state != .idle }
        let ended = form.state
        let stagesShown = form.stages.state
        let requests = scene.transport.count(.post, Self.registerPath) - 1
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(ended == .filling(.failed(.registrationAbandoned(.invalidParameters(.terms(.policiesMissing))))))
        #expect(stagesShown == .idle)
        #expect(requests == 1)
        #expect(end == .quit)
    }

    /// The account `POST /register` creates.
    static let created = #"{"user_id":"@me:fabric.test","access_token":"issued-token","device_id":"NEWDEVICE"}"#

    /// The challenge of the one flow `[m.login.terms]` in session `terms-session` with `terms` as its parameters.
    static func challenge(terms: String) -> String {
        #"{"session":"terms-session","flows":[{"stages":["m.login.terms"]}],"params":{"m.login.terms":\#(terms)}}"#
    }

    /// Opens the registration form of `signIn` on the server the tests type.
    static func registrationForm(of signIn: SignInSurface, in scene: AppScene) async throws -> RegistrationModel {
        signIn.model.submitServer(SignInCompositionTests.server)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        signIn.model.requestRegistration()
        await scene.settle { signIn.registration != nil || !SignInCompositionTests.asksForRegistration(signIn.model.state) }
        return try #require(signIn.registration)
    }

    /// Whether the form shows a failure.
    static func hasFailed(_ state: RegistrationFormState) -> Bool {
        if case .filling(.some) = state {
            return true
        }
        return false
    }
}

/// A request body that is not a JSON object.
struct RequestBodyNotAnObject: Error {}
