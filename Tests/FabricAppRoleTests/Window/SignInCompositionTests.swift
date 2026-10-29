import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Sign-in in the composed app (ES 1.4.3, EI 1.9): with no account on the Mac the window shows the sign-in form, and a
/// sign-in that the server answers becomes an account (registry row, sealing item, bound store, Olm account,
/// credentials, bootstrap checklist) that the window then shows.
///
/// Weaker oracle for the server: the wire answers discovery and `POST /login` as a homeserver would (the scene has no
/// network); sign-in against tuwunel is W4.3's integration suite and the bundle's OAuth check is ES-S1 in `gui`. What
/// these tests check is the app role's part: the form is offered, the production executor and store step run over the
/// process's coordinator and Keychain, browser callbacks that reach `application(_:open:)` finish the browser stage, and
/// the new account replaces the form.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(1)))
struct SignInCompositionTests {
    /// A Mac with no account launches to the sign-in form; a password sign-in creates the account, whose store custody
    /// finds usable and whose creation transaction seeded the bootstrap checklist, and the window shows its room list in
    /// place of the form.
    @Test func passwordSignInOnAnEmptyMacCreatesTheAccountAndShowsIt() async throws {
        // Arrange
        let scene = try AppScene()
        Self.scriptHomeserver(on: scene.transport, flows: #"[{"type":"m.login.password"}]"#)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)
        let formShown = composition.window?.sidebar.shown === signIn.controller

        // Act
        signIn.model.submitServer(Self.server)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        let methods = signIn.model.state
        signIn.model.signIn(user: "me", password: "secret")
        await scene.settle { composition.window?.session != nil }
        let shown = try #require(composition.window?.session?.surface.account)
        let verdict = await StoreCustody(
            custodian: scene.custodian, host: FixedHost(), bindings: StoreBindingReader(profile: .host), root: scene.paths
        ).check(shown.key, deadline: .background)
        let checklist = try await scene.read(shown.key) { snapshot throws(StoreFailure) in try DeviceBootstrap.rows(in: snapshot).count }
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(formShown)
        #expect(Self.isChoosing(methods), "\(methods)")
        #expect(shown.userId == AppScene.me)
        #expect(shown.deviceId == (try DeviceId("NEWDEVICE")))
        #expect(shown.stage == .active)
        #expect(Self.isUsable(verdict))
        #expect(checklist == BootstrapItem.allCases.count)
        #expect(composition.signIn == nil)
        #expect(scene.milestones.index(of: "signedIn") != nil)
        #expect(scene.transport.paths.contains("/_matrix/client/v3/login"))
        #expect(end == .quit)
    }

    /// Single sign-on opens the browser sheet; its callback reaches the app as an opened URL, which the composition hands
    /// to the waiting session instead of the activation queue, and the sign-in completes with the callback's login
    /// token. A URL that is not the callback passes on to the queue.
    @Test func singleSignOnCallbackFromAnOpenedURLFinishesTheSignIn() async throws {
        // Arrange
        let scene = try AppScene()
        Self.scriptHomeserver(on: scene.transport, flows: #"[{"type":"m.login.sso"}]"#)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)
        signIn.model.submitServer(Self.server)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        guard case .choosing(let options, _) = signIn.model.state, let choice = options.singleSignOn.first else {
            Issue.record("the server's single sign-on is not offered: \(signIn.model.state)")
            return
        }
        signIn.model.signIn(singleSignOn: choice)
        await scene.settle { !scene.browser.requests.isEmpty }
        let callback = "\(BuildIdentity.channel.bundleIdentifier):/sso/callback?loginToken=token-from-the-browser"
        let other = "x-fabric-open://n?v=1&k=lastState"

        // Act
        let passedOn = composition.takeSignInCallbacks([other, callback])
        await scene.settle { composition.window?.session != nil }
        let shown = composition.window?.session?.surface.account
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(passedOn == [other])
        #expect(shown?.deviceId == (try DeviceId("NEWDEVICE")))
        #expect(scene.browser.requests.count == 1)
        #expect(end == .quit)
    }

    /// Creating an account on a legacy server swaps the sign-in form for the registration form with a Back button;
    /// Back returns to the server's sign-in methods and the sign-in form.
    @Test func registrationFormReplacesTheSignInFormAndBackReturnsToIt() async throws {
        // Arrange
        let scene = try AppScene()
        Self.scriptHomeserver(on: scene.transport, flows: #"[{"type":"m.login.password"}]"#)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let signIn = try #require(composition.signIn)
        let signInForm = signIn.controller.form
        signIn.model.submitServer(Self.server)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }

        // Act
        signIn.model.requestRegistration()
        await scene.settle { signIn.registration != nil }
        let registrationForm = signIn.controller.form
        let backShown = !signIn.controller.backButton.isHidden
        signIn.controller.goBack(nil)
        await scene.settle { signIn.registration == nil }
        let returned = signIn.model.state
        let backHidden = signIn.controller.backButton.isHidden
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(registrationForm !== signInForm)
        #expect(backShown)
        #expect(Self.isChoosing(returned), "\(returned)")
        #expect(backHidden)
        #expect(signIn.controller.form !== registrationForm)
        #expect(end == .quit)
    }

    /// ES-S1's suite setting: with no account, the form looks up the configured server by itself and starts its OAuth
    /// sign-in once the methods are shown, so the browser sheet opens on the authorisation endpoint with a device scope
    /// and the owner only continues there.
    @Test func suiteSignInLooksUpTheServerAndOpensItsOAuthSheetByItself() async throws {
        // Arrange
        let scene = try AppScene()
        Self.scriptHomeserver(on: scene.transport, flows: #"[{"type":"m.login.password"}]"#)
        scene.transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 200, body: Self.oauthMetadata)
        scene.transport.answer(.post, "/oauth/register", status: 201, body: #"{"client_id":"fabric-client"}"#)
        let composition = scene.composition(signIn: .oauth(server: Self.server))

        // Act
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.settle { !scene.browser.requests.isEmpty || composition.signIn.map { Self.hasStopped($0.model.state) } == true }
        let opened = try #require(scene.browser.requests.first?.url, "\(String(describing: composition.signIn?.model.state))")
        let query = URLComponents(url: opened, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let state = composition.signIn?.model.state
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(opened.path() == "/oauth/authorize")
        #expect(query.first { $0.name == "client_id" }?.value == "fabric-client")
        #expect(query.first { $0.name == "scope" }?.value?.contains("urn:matrix:client:device:") == true)
        #expect(state.map(Self.isWorkingOnOAuth) == true)
        #expect(end == .quit)
    }

    /// On a server that answers discovery as matrix.org does (OAuth metadata, and legacy flows whose `m.login.sso` sets
    /// `oauth_aware_preferred`), the window's sign-in form offers only the OAuth path: the controls its methods screen
    /// shows are Continue in Browser, one Create Account (the sign-up page) and Sign In with Another Device, with no
    /// password fields, no legacy Create Account and no single sign-on. The legacy entry points send nothing, and Create Account opens the authorisation server's sign-up
    /// page (`prompt=create`); no `POST /register` or `POST /login` is ever sent (spec v1.18, EI S14).
    @Test func serverThatPrefersOAuthOffersOnlyTheOAuthPathAndNeverRegisters() async throws {
        // Arrange
        let scene = try AppScene()
        Self.scriptMatrixOrg(on: scene.transport)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)
        signIn.model.submitServer("matrix.org")
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        let methods = signIn.model.state

        // Act
        signIn.model.signIn(user: "me", password: "secret")
        signIn.model.signIn(singleSignOn: .homeserverChoice)
        signIn.model.requestRegistration()
        signIn.model.continueAsGuest(name: "Me")
        let afterLegacy = signIn.model.state
        signIn.model.signInWithOAuth(.signUp)
        await scene.settle { !scene.browser.requests.isEmpty || composition.signIn.map { Self.hasStopped($0.model.state) } == true }
        let opened = try #require(scene.browser.requests.first?.url, "\(scene.transport.paths)")
        let query = URLComponents(url: opened, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let end = await scene.quit(composition, run: run)

        // Assert
        guard case .choosing(let options, nil) = methods else {
            Issue.record("the methods are not shown: \(methods)")
            return
        }
        #expect(options.oauth?.metadata.issuer == "https://account.matrix.org/")
        #expect(options.accountCreation == .oauth)
        #expect(options.oauth?.signsInWithAnotherDevice == true)
        #expect(!options.password)
        #expect(options.singleSignOn.isEmpty)
        #expect(!options.guest)
        #expect(options.controls == [.browser, .oauthSignUp, .anotherDevice])
        #expect(afterLegacy == methods)
        #expect(signIn.registration == nil)
        #expect(opened.host() == "account.matrix.org")
        #expect(opened.path() == "/authorize")
        #expect(query.first { $0.name == "prompt" }?.value == "create")
        #expect(scene.transport.count(.post, "/_matrix/client/v3/register") == 0)
        #expect(scene.transport.count(.post, "/_matrix/client/v3/login") == 0)
        #expect(scene.transport.paths.allSatisfy { !$0.hasSuffix("/register") })
        #expect(end == .quit)
    }

    /// Discovery in the composed app asks `.well-known` of the hostname of what the user typed, its port dropped (spec
    /// "Server discovery" steps 2 and 3), and after the 404 asks `/versions` of the server name with its port: the URLs
    /// on the wire, built by the process's coordinator, are exactly those.
    @Test func discoveryAsksTheHostnameOfAServerNameWithAPort() async throws {
        // Arrange
        let scene = try AppScene()
        Self.scriptHomeserver(on: scene.transport, flows: #"[{"type":"m.login.password"}]"#)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)

        // Act
        signIn.model.submitServer("@ada:example.org:8448")
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        let state = signIn.model.state
        let urls = scene.transport.urls
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(Self.isChoosing(state), "\(state)")
        #expect(urls.filter { $0.contains("/.well-known/") } == ["https://example.org/.well-known/matrix/client"])
        #expect(urls.filter { $0.hasSuffix("/_matrix/client/versions") } == ["https://example.org:8448/_matrix/client/versions"])
        #expect(end == .quit)
    }

    /// A `.well-known` that answers 503 is the spec's `FAIL_PROMPT`: the form asks the user to confirm or correct the
    /// server, carrying the failure, and no `/versions` request is sent to a guessed base URL.
    @Test func wellKnownServerErrorAsksTheUserInsteadOfFallingBack() async throws {
        // Arrange
        let scene = try AppScene()
        Self.scriptHomeserver(on: scene.transport, flows: #"[{"type":"m.login.password"}]"#)
        scene.transport.answer(.get, "/.well-known/matrix/client", status: 503, body: #"{"errcode":"M_UNKNOWN","error":"Service unavailable"}"#)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)

        // Act
        signIn.model.submitServer("example.org")
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        let state = signIn.model.state
        let wellKnown = scene.transport.count(.get, "/.well-known/matrix/client")
        let versions = scene.transport.count(.get, "/_matrix/client/versions")
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(state == .confirmingServer(.wellKnownUnavailable(.serverUnavailable(status: 503))))
        #expect(wellKnown == 1)
        #expect(versions == 0)
        #expect(end == .quit)
    }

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
        let earlyRequests = scene.transport.count(.post, Self.registerPath)
        scene.transport.answer(
            .post, Self.registerPath, status: 200, body: #"{"user_id":"@me:fabric.test","access_token":"issued-token","device_id":"NEWDEVICE"}"#)
        stages.setAccepted("terms_of_service", true)
        stages.acceptTerms()
        await scene.settle { composition.window?.session != nil }
        let shown = composition.window?.session?.surface.account
        let bodies = try scene.transport.requests(.post, Self.registerPath).map { try Self.object($0.body) }
        let end = await scene.quit(composition, run: run)

        // Assert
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
        signIn.model.submitServer(Self.server)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        signIn.model.requestRegistration()
        await scene.settle { signIn.registration != nil }
        let form = try #require(signIn.registration)

        // Act
        form.register(username: "me", password: "secret", confirmation: "secret")
        await scene.settle { if case .filling(.some) = form.state { true } else { false } }
        let ended = form.state
        let stagesShown = form.stages.state
        let requests = scene.transport.count(.post, Self.registerPath)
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
    /// the one flow `[m.login.terms]` in session `terms-session`, with `terms` as the stage's parameters.
    static func scriptRegistration(on transport: CountingTransport, terms: String) {
        scriptHomeserver(on: transport, flows: #"[{"type":"m.login.password"}]"#)
        transport.answer(.get, "/_matrix/client/v3/register/available", status: 200, body: #"{"available":true}"#)
        transport.answer(
            .post, registerPath, status: 401,
            body: #"{"session":"terms-session","flows":[{"stages":["m.login.terms"]}],"params":{"m.login.terms":\#(terms)}}"#)
    }

    /// Opens the registration form of `signIn`, submits it and returns its stage sheet once the terms stage shows.
    static func registrationStages(of signIn: SignInSurface, in scene: AppScene) async throws -> UIAStageModel {
        signIn.model.submitServer(server)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        signIn.model.requestRegistration()
        await scene.settle { signIn.registration != nil }
        let form = try #require(signIn.registration)
        form.register(username: "me", password: "secret", confirmation: "secret")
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

    /// The server the tests type.
    static let server = "https://offline.invalid"

    /// Answers discovery with `flows` as `GET /login`, no well-known file and no OAuth server, and `POST /login` with a
    /// new device of `@me:fabric.test`.
    static func scriptHomeserver(on transport: CountingTransport, flows: String) {
        let unrecognized = #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#
        transport.answer(.get, "/.well-known/matrix/client", status: 404, body: unrecognized)
        transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.11","v1.12"]}"#)
        transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 404, body: unrecognized)
        transport.answer(.get, "/_matrix/client/v3/login", status: 200, body: #"{"flows":\#(flows)}"#)
        transport.answer(
            .post, "/_matrix/client/v3/login", status: 200,
            body: #"{"user_id":"@me:fabric.test","access_token":"issued-token","device_id":"NEWDEVICE"}"#)
    }

    /// Answers discovery with matrix.org's own answers (`MatrixOrgAnswers`) and dynamic client registration at its
    /// authorisation server; any other request fails as not connected.
    static func scriptMatrixOrg(on transport: CountingTransport) {
        transport.answer(.get, "/.well-known/matrix/client", status: 200, body: MatrixOrgAnswers.wellKnown)
        transport.answer(.get, "/_matrix/client/versions", status: 200, body: MatrixOrgAnswers.versions)
        transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 200, body: MatrixOrgAnswers.authMetadata)
        transport.answer(.get, "/_matrix/client/v3/login", status: 200, body: MatrixOrgAnswers.loginFlows)
        transport.answer(.post, "/oauth2/registration", status: 201, body: #"{"client_id":"fabric-client"}"#)
    }

    /// Whether the form offers the server's methods.
    static func isChoosing(_ state: SignInState) -> Bool {
        if case .choosing = state {
            return true
        }
        return false
    }

    /// The metadata of an authorisation server at the scripted homeserver, with dynamic registration.
    static let oauthMetadata = [
        #"{"issuer":"https://offline.invalid/","authorization_endpoint":"https://offline.invalid/oauth/authorize","#,
        #""token_endpoint":"https://offline.invalid/oauth/token","registration_endpoint":"https://offline.invalid/oauth/register","#,
        #""response_types_supported":["code"],"grant_types_supported":["authorization_code","refresh_token"],"#,
        #""response_modes_supported":["query","fragment"],"code_challenge_methods_supported":["S256"]}"#,
    ].joined()

    /// Whether the form came back to the user with a problem, so nothing more happens by itself.
    static func hasStopped(_ state: SignInState) -> Bool {
        switch state {
        case .askingServer(.some), .choosing(_, .some), .confirmingServer: true
        case .askingServer(.none), .discovering, .choosing(_, .none), .working, .showingDeviceGrant, .registrationRequested, .signedIn: false
        }
    }

    /// Whether the form runs an OAuth sign-in.
    static func isWorkingOnOAuth(_ state: SignInState) -> Bool {
        if case .working(_, .oauth(.signIn)) = state {
            return true
        }
        return false
    }

    /// Whether custody found the store usable.
    static func isUsable(_ verdict: CustodyVerdict) -> Bool {
        if case .usable = verdict {
            return true
        }
        return false
    }
}

/// A request body that is not a JSON object.
struct RequestBodyNotAnObject: Error {}
