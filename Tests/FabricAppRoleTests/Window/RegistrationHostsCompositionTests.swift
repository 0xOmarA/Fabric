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

/// Where the composed app's registration form gets the hosts a phone stage's code may go to (EI 1.34, ES 1.4.3): the
/// discovered profile's `ValidationHosts` (its homeserver, the identity server its `.well-known` declares and the issuer
/// of its authorisation-server metadata), carried by `SignInOptions.validationHosts` through the window's
/// `SignInSurface` and the form to the production executor. A form wired to narrower hosts, or to another server's,
/// would refuse a `submit_url` on the declared identity server or the issuer and open the fallback page instead.
///
/// Weaker oracle for the server: the wire answers as a homeserver would (the scene has no network).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RegistrationHostsCompositionTests {
    /// Registration in the composed app on a server whose `.well-known` declares an identity server and whose
    /// authorisation-server metadata names an issuer, both on hosts other than the homeserver's: a phone stage whose
    /// `submit_url` is on either host keeps the native code entry, with no fallback page, the typed code goes to exactly
    /// that URL as `{sid, client_secret, token}`, and the account is created and shown.
    ///
    /// Weaker oracle for the server: the wire answers as a homeserver would (the scene has no network).
    @Test(arguments: [identityServerSubmitURL, issuerSubmitURL])
    func registrationPhoneCodeGoesToTheDiscoveredServersOwnHosts(submitURL: String) async throws {
        // Arrange
        let scene = try AppScene()
        Self.scriptServer(on: scene.transport, submitURL: submitURL)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)
        let form = try await Self.registrationForm(of: signIn, in: scene)
        form.register(username: "me", password: "Correct-Horse-9", confirmation: "Correct-Horse-9")
        await scene.settle { form.stages.state != .idle || RegistrationTermsCompositionTests.hasFailed(form.state) }
        let numberAsked = form.stages.state

        // Act
        try form.stages.submitPhoneNumber(country: "GB", number: "07700900123")
        await scene.settle { Self.codeAsked(form.stages.state) != nil || Self.hasStopped(form, composition, scene) }
        let codeAsked = Self.codeAsked(form.stages.state)
        try form.stages.submitPhoneCode("123456")
        await scene.settle { Self.hasStopped(form, composition, scene) }
        let pages = scene.browser.requests.map(\.url)
        let shown = composition.window?.session?.surface.account
        let submitted = scene.transport.urls.filter { $0 == submitURL }
        let submissions = try scene.transport.requests(.post, Self.path(of: submitURL)).map {
            try RegistrationTermsCompositionTests.object($0.body)
        }
        let tokenRequests = try scene.transport.requests(.post, Self.requestTokenPath).map {
            try RegistrationTermsCompositionTests.object($0.body)
        }
        let sentToRegister = try scene.transport.requests(.post, RegistrationTermsCompositionTests.registerPath).map {
            try RegistrationTermsCompositionTests.object($0.body)
        }
        let probe = sentToRegister.first
        let registrations = sentToRegister.dropFirst()
        let end = await scene.quit(composition, run: run)

        // Assert
        let phoneSession = try UIASessionID("phone-session")
        #expect(numberAsked == .asking(UIAStageRequest(session: phoneSession, step: .collectPhoneNumber, previousAttempt: .none)))
        #expect(codeAsked?.session.submitURL == (try EndpointURL(submitURL)))
        #expect(codeAsked?.code == .submitURL)
        #expect(pages.isEmpty, "\(pages)")
        #expect(submitted == [submitURL])
        let secret = tokenRequests.first?["client_secret"]
        #expect(tokenRequests.count == 1)
        #expect(submissions.count == 1)
        #expect(submissions.first?["sid"] == "sid-7")
        #expect(submissions.first?["token"] == "123456")
        #expect(secret != nil && submissions.first?["client_secret"] == secret)
        #expect(probe == [:])
        #expect(registrations.count == 2)
        guard case .object(let auth)? = registrations.last?["auth"] else {
            Issue.record("the second /register carried no auth object")
            return
        }
        #expect(auth["type"] == "m.login.msisdn")
        #expect(auth["session"] == "phone-session")
        guard case .object(let credentials)? = auth["threepid_creds"] else {
            Issue.record("the phone stage's auth carried no threepid_creds object")
            return
        }
        #expect(credentials["sid"] == "sid-7")
        #expect(secret != nil && credentials["client_secret"] == secret)
        #expect(shown?.userId == AppScene.me)
        #expect(end == .quit)
    }

    /// The server name the tests type; its `.well-known` names the homeserver, identity server and issuer below.
    static let serverName = "example.org"

    /// A `submit_url` on the identity server the `.well-known` declares.
    nonisolated static let identityServerSubmitURL = "https://id.example.org/_matrix/identity/v2/validate/msisdn/submitToken"

    /// A `submit_url` on the host of the issuer the authorisation-server metadata names.
    nonisolated static let issuerSubmitURL = "https://auth.example.org/_matrix/client/unstable/add_threepid/msisdn/submit_token"

    /// The path of `POST /register/msisdn/requestToken`.
    static let requestTokenPath = "/_matrix/client/v3/register/msisdn/requestToken"

    /// The `.well-known` document: the homeserver at `matrix.example.org` and the identity server at `id.example.org`.
    static let wellKnown = #"{"m.homeserver":{"base_url":"https://matrix.example.org"},"m.identity_server":{"base_url":"https://id.example.org"}}"#

    /// Authorisation-server metadata naming the issuer `https://auth.example.org/`, without `prompt=create`, so the
    /// sheet's way to create an account is the legacy registration form beside the password sign-in.
    static let authMetadata = [
        #"{"issuer":"https://auth.example.org/","authorization_endpoint":"https://auth.example.org/authorize","#,
        #""token_endpoint":"https://auth.example.org/oauth2/token","registration_endpoint":"https://auth.example.org/oauth2/registration","#,
        #""response_types_supported":["code"],"grant_types_supported":["authorization_code","refresh_token"],"#,
        #""response_modes_supported":["query","fragment"],"code_challenge_methods_supported":["S256"],"prompt_values_supported":["login"]}"#,
    ].joined()

    /// Scripts discovery of `example.org` (the `.well-known` document, the identity server's status check, `/versions`,
    /// the metadata and a password-only `GET /login`) and a registration whose one flow is `[m.login.msisdn]` in session
    /// `phone-session`, which it answers to the methods page's registration probe and to the form's first request: the
    /// token request answers `sid-7` with `submitURL`, the code submission succeeds, and the form's second
    /// `POST /register` creates the account.
    static func scriptServer(on transport: CountingTransport, submitURL: String) {
        transport.answer(.get, "/.well-known/matrix/client", status: 200, body: wellKnown)
        transport.answer(.get, "/_matrix/identity/v2", status: 200, body: "{}")
        transport.answer(.get, "/_matrix/client/versions", status: 200, body: SignInCompositionTests.oauthVersions)
        transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 200, body: authMetadata)
        transport.answer(.get, "/_matrix/client/v3/login", status: 200, body: #"{"flows":[{"type":"m.login.password"}]}"#)
        transport.answer(.get, "/_matrix/client/v3/register/available", status: 200, body: #"{"available":true}"#)
        transport.answer(.post, RegistrationTermsCompositionTests.registerPath, status: 200, body: RegistrationTermsCompositionTests.created)
        let challenge = #"{"session":"phone-session","flows":[{"stages":["m.login.msisdn"]}],"params":{}}"#
        transport.answerOnce(.post, RegistrationTermsCompositionTests.registerPath, status: 401, body: challenge)
        transport.answerOnce(.post, RegistrationTermsCompositionTests.registerPath, status: 401, body: challenge)
        transport.answer(.post, requestTokenPath, status: 200, body: #"{"sid":"sid-7","submit_url":"\#(submitURL)"}"#)
        transport.answer(.post, path(of: submitURL), status: 200, body: #"{"success":true}"#)
    }

    /// The URL path of `url`.
    static func path(of url: String) -> String {
        URLComponents(string: url)?.path ?? url
    }

    /// Opens the registration form of `signIn` on `serverName`.
    static func registrationForm(of signIn: SignInSurface, in scene: AppScene) async throws -> RegistrationModel {
        signIn.model.submitServer(serverName)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        signIn.model.requestRegistration()
        await scene.settle { signIn.registration != nil || !SignInCompositionTests.asksForRegistration(signIn.model.state) }
        return try #require(signIn.registration, "\(signIn.model.state)")
    }

    /// The phone validation whose code the sheet asks for, when it asks for one.
    static func codeAsked(_ state: UIAStageState) -> PhoneValidation? {
        guard case .asking(let request) = state, case .awaitPhoneValidation(let validation) = request.step else {
            return nil
        }
        return validation
    }

    /// Whether the registration came to an end the test can read: the account is shown, a browser page (the phone
    /// stage's fallback) opened, or the form shows a failure.
    static func hasStopped(_ form: RegistrationModel, _ composition: AppComposition, _ scene: AppScene) -> Bool {
        composition.window?.session != nil || !scene.browser.requests.isEmpty || RegistrationTermsCompositionTests.hasFailed(form.state)
    }
}
