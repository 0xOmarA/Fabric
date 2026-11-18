import FabricAPI
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestTime
import Testing

@testable import FabricAccount
@testable import FabricUI

/// `SignInModel`: discovery, the offered methods, each way of signing in, and every way an attempt can end.
@MainActor
struct SignInModelTests {
    /// The account every successful scenario creates.
    private static let account = try! AccountKey("0123456789abcdef0123456789abcdef")

    /// A model over `script`, creating `account` for every session, with the methods screen already shown for `profile`;
    /// its registration probe's 5 s run on a manual clock no test moves, so the scripted probe's answer always decides.
    private static func harness(
        _ script: ScriptedSignInBackend.Script, profile: HomeserverProfile, completion: ScriptedAccountCompletion? = nil
    ) async -> SignInHarness {
        var script = script
        script.discovery = { _ in .ready(profile) }
        let backend = ScriptedSignInBackend(script)
        let accounts = completion ?? ScriptedAccountCompletion(.success(account))
        let model = SignInModel(backend: backend, accounts: accounts, deviceName: "Fabric on this Mac", time: ManualTimeSource().timeSource)
        model.submitServer("example.org")
        await model.settled()
        return SignInHarness(model: model, backend: backend, accounts: accounts)
    }

    /// Both password and single sign-on of the fixture server.
    nonisolated private static let passwordAndSSO = AuthFixtures.legacyProfile([
        LoginFlow(type: .password),
        LoginFlow(type: .sso, identityProviders: [IdentityProvider(id: "github", name: UserText("GitHub"))]),
    ])

    /// The methods page of `profile` as the sheet shows it once the scripted registration probe found registration
    /// open (a page that is not probed keeps `.notOffered`).
    nonisolated private static func shown(_ profile: HomeserverProfile) -> SignInOptions {
        SignInOptions(profile).applying(registration: .offered(ScriptedSignInBackend.openRegistration), gaveUp: false)
    }

    /// A server name leads through discovery to the methods the server offers.
    @Test func serverNameShowsTheMethodsTheServerOffers() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordAndSSO) }
        let backend = ScriptedSignInBackend(script)
        let model = SignInModel(backend: backend, accounts: ScriptedAccountCompletion(.success(Self.account)), deviceName: nil, time: ManualTimeSource().timeSource)

        // Act
        model.submitServer("  example.org ")
        await model.settled()
        let state = model.state

        // Assert
        let expected = Self.shown(Self.passwordAndSSO)
        #expect(state == .choosing(expected, nil))
        #expect(expected.password)
        #expect(expected.singleSignOn == [.provider(id: "github", name: UserText("GitHub"))])
        #expect(expected.passwordReset == .offered(PasswordResetOffer(hosts: expected.validationHosts, media: .emailAndPhone)))
        #expect(backend.calls == [.discover(.serverName(try ServerName("example.org")))])
    }

    /// An empty field is reported without any request.
    @Test func emptyServerFieldShowsTheEntryProblemWithoutARequest() async {
        // Arrange
        let backend = ScriptedSignInBackend(ScriptedSignInBackend.Script())
        let model = SignInModel(backend: backend, accounts: ScriptedAccountCompletion(.success(Self.account)), deviceName: nil, time: ManualTimeSource().timeSource)

        // Act
        model.submitServer("   ")
        await model.settled()

        // Assert
        #expect(model.state == .askingServer(.entry(.empty)))
        #expect(backend.calls.isEmpty)
    }

    /// A prompt outcome asks for confirmation, and the corrected address is looked up as a URL.
    @Test func unusableDiscoveryDataAsksForTheAddressAndRetriesWithTheCorrection() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { input in
            if case .url = input { .ready(Self.passwordAndSSO) } else { .prompt(.wellKnownInvalid) }
        }
        let backend = ScriptedSignInBackend(script)
        let model = SignInModel(backend: backend, accounts: ScriptedAccountCompletion(.success(Self.account)), deviceName: nil, time: ManualTimeSource().timeSource)
        model.submitServer("example.org")
        await model.settled()
        let prompted = model.state

        // Act
        model.submitServer("https://matrix.example.org")
        await model.settled()
        let ready = model.state

        // Assert
        #expect(prompted == .confirmingServer(.wellKnownInvalid))
        #expect(ready == .choosing(Self.shown(Self.passwordAndSSO), nil))
        #expect(backend.calls.last { if case .discover = $0 { true } else { false } } == .discover(.url(try HomeserverURL(validating: "https://matrix.example.org"))))
    }

    /// A server that is not a usable homeserver returns to the field with the specific problem.
    @Test func failedDiscoveryReturnsToTheFieldWithItsProblem() async {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .failed(.unsupportedVersions(AuthFixtures.versions)) }
        let model = SignInModel(
            backend: ScriptedSignInBackend(script), accounts: ScriptedAccountCompletion(.success(Self.account)), deviceName: nil,
            time: ManualTimeSource().timeSource)

        // Act
        model.submitServer("example.org")
        await model.settled()
        let state = model.state

        // Assert
        #expect(state == .askingServer(.discovery(.unsupportedVersions(AuthFixtures.versions))))
    }

    /// A server whose profile offers no method at all never shows an empty methods screen.
    @Test func serverOfferingNoMethodReturnsToTheFieldAsNoSignInMethods() async {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(AuthFixtures.legacyProfile([])) }
        let model = SignInModel(
            backend: ScriptedSignInBackend(script), accounts: ScriptedAccountCompletion(.success(Self.account)), deviceName: nil,
            time: ManualTimeSource().timeSource)

        // Act
        model.submitServer("example.org")
        await model.settled()
        let state = model.state

        // Assert
        #expect(state == .askingServer(.discovery(.noSignInMethods)))
    }

    /// A password sign-in creates the account from the session and finishes.
    @Test func passwordSignInCreatesTheAccountFromItsSession() async throws {
        // Arrange
        let session = try AuthFixtures.session()
        var script = ScriptedSignInBackend.Script()
        script.password = { session }
        let harness = await Self.harness(script, profile: Self.passwordAndSSO)
        let model = harness.model
        let backend = harness.backend
        let accounts = harness.accounts

        // Act
        model.signIn(user: "ada", password: "correct horse")
        await model.settled()
        let state = model.state

        // Assert
        #expect(state == .signedIn(Self.account))
        #expect(accounts.sessions == [session])
        #expect(backend.calls.last == .password(.user("ada")))
    }

    /// An email address in the name field signs in with the third-party identifier of the spec's canonical form
    /// (trimmed, case-folded), not as a user name the server can never match.
    @Test func emailEntrySignsInWithAThirdPartyIdentifier() async {
        // Arrange
        let harness = await Self.harness(ScriptedSignInBackend.Script(), profile: Self.passwordAndSSO)

        // Act
        let identifiers = await Self.identifiers(sentFor: [" Ada@Example.org ", "Strauß@Example.com"], by: harness)

        // Assert
        #expect(
            identifiers == [
                .thirdParty(medium: "email", address: "ada@example.org", extensions: JSONObject()),
                .thirdParty(medium: "email", address: "strauss@example.com", extensions: JSONObject()),
            ])
    }

    /// A Matrix ID and a bare local part stay `m.id.user` identifiers, sent as typed.
    @Test func matrixIdAndLocalpartStayUserIdentifiers() async {
        // Arrange
        let harness = await Self.harness(ScriptedSignInBackend.Script(), profile: Self.passwordAndSSO)

        // Act
        let identifiers = await Self.identifiers(sentFor: ["@ada:example.org", "ada", "@ada@weird:example.org"], by: harness)

        // Assert
        #expect(identifiers == [.user("@ada:example.org"), .user("ada"), .user("@ada@weird:example.org")])
    }

    /// The identifier each of `entries` was sent with, one password sign-in after another, each refused as wrong
    /// credentials by the default script.
    private static func identifiers(sentFor entries: [String], by harness: SignInHarness) async -> [UserIdentifier] {
        var sent: [UserIdentifier] = []
        for entry in entries {
            harness.model.signIn(user: entry, password: "secret")
            await harness.model.settled()
            if case .password(let identifier) = harness.backend.calls.last {
                sent.append(identifier)
            }
        }
        return sent
    }

    /// A rejected password returns to the methods with the credentials notice, ready for another try.
    @Test func wrongPasswordReturnsToTheMethodsWithTheCredentialsNotice() async {
        // Arrange
        let script = ScriptedSignInBackend.Script()
        let harness = await Self.harness(script, profile: Self.passwordAndSSO)
        let model = harness.model
        let accounts = harness.accounts

        // Act
        model.signIn(user: "ada", password: "wrong")
        await model.settled()
        let state = model.state

        // Assert
        #expect(state == .choosing(Self.shown(Self.passwordAndSSO), .wrongCredentials))
        #expect(accounts.sessions.isEmpty)
    }

    /// Closing the browser sheet is the user's choice: the methods return with no notice.
    @Test func closingTheBrowserSheetReturnsToTheMethodsWithoutANotice() async {
        // Arrange
        let script = ScriptedSignInBackend.Script()
        let harness = await Self.harness(script, profile: Self.passwordAndSSO)
        let model = harness.model
        let backend = harness.backend

        // Act
        model.signIn(singleSignOn: .provider(id: "github", name: UserText("GitHub")))
        await model.settled()
        let state = model.state

        // Assert
        #expect(state == .choosing(Self.shown(Self.passwordAndSSO), nil))
        #expect(backend.calls.last == .singleSignOn(.identityProvider("github"), .signIn))
    }

    /// A server that signed the user in but whose account cannot be created locally says so and offers the methods again.
    @Test func accountCreationFailureReturnsToTheMethodsWithItsNotice() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        let session = try AuthFixtures.session()
        script.password = { session }
        let completion = ScriptedAccountCompletion(.failure(.identifiers))
        let harness = await Self.harness(script, profile: Self.passwordAndSSO, completion: completion)
        let model = harness.model

        // Act
        model.signIn(user: "ada", password: "pw")
        await model.settled()
        let state = model.state

        // Assert
        #expect(state == .choosing(Self.shown(Self.passwordAndSSO), .accountNotCreated(.identifiers)))
        #expect(completion.sessions == [session])
    }

    /// OAuth sign-up passes the sign-up intent and the server's metadata to the executor.
    @Test func oauthSignUpRunsTheSignUpIntentAndFinishes() async throws {
        // Arrange
        let session = try AuthFixtures.session()
        var script = ScriptedSignInBackend.Script()
        script.oauth = { session }
        let profile = try AuthFixtures.oauthProfile(createsAccounts: true, deviceGrant: false)
        let harness = await Self.harness(script, profile: profile)
        let model = harness.model
        let backend = harness.backend

        // Act
        model.signInWithOAuth(.signUp)
        await model.settled()
        let state = model.state

        // Assert
        #expect(state == .signedIn(Self.account))
        #expect(backend.calls.last == .oauth(.signUp))
    }

    /// A method the server does not offer cannot be started: nothing is sent and the state does not change.
    @Test func startingAMethodTheServerDoesNotOfferDoesNothing() async throws {
        // Arrange
        let profile = try AuthFixtures.oauthProfile(createsAccounts: false, deviceGrant: false)
        let harness = await Self.harness(ScriptedSignInBackend.Script(), profile: profile)
        let model = harness.model
        let backend = harness.backend
        let before = model.state

        // Act
        model.signInWithAnotherDevice()

        // Assert
        #expect(model.state == before)
        #expect(backend.calls.count == 1)
    }

    /// The device grant shows its code while it polls and finishes when approved.
    @Test func deviceGrantShowsItsCodeThenSignsInWhenApproved() async throws {
        // Arrange
        let session = try AuthFixtures.session()
        let approved = Gate()
        let prompt = DeviceGrantPrompt(
            DeviceAuthorizationResponse(
                deviceCode: DeviceCode("device"), userCode: "ABCD-EFGH", verificationURI: "https://auth.example.org/link",
                verificationURIComplete: "https://auth.example.org/link?code=ABCD-EFGH", expiresIn: 300))
        var script = ScriptedSignInBackend.Script()
        script.deviceGrant = { presenter in
            await presenter.show(prompt)
            await approved.wait()
            return session
        }
        let profile = try AuthFixtures.oauthProfile(createsAccounts: false, deviceGrant: true)
        let harness = await Self.harness(script, profile: profile)
        let model = harness.model

        // Act
        model.signInWithAnotherDevice()
        await model.awaitHeld(at: approved)
        let showing = model.state
        approved.open()
        await model.settled()
        let done = model.state

        // Assert
        #expect(showing == .showingDeviceGrant(SignInOptions(profile), prompt))
        #expect(done == .signedIn(Self.account))
    }

    /// A session that arrives after the user cancelled still becomes an account, so no device is orphaned.
    @Test func sessionArrivingAfterCancelStillBecomesAnAccount() async throws {
        // Arrange
        let session = try AuthFixtures.session()
        let release = Gate()
        var script = ScriptedSignInBackend.Script()
        script.password = {
            await release.wait()
            return session
        }
        let harness = await Self.harness(script, profile: Self.passwordAndSSO)
        let model = harness.model
        model.signIn(user: "ada", password: "pw")
        await model.awaitHeld(at: release)
        model.cancel()

        // Act
        release.open()
        await model.settled()
        let state = model.state

        // Assert
        #expect(state == .signedIn(Self.account))
        #expect(harness.accounts.sessions == [session])
    }

    /// A failure that arrives after the user cancelled is discarded and shows nothing.
    @Test func failureArrivingAfterCancelIsDiscarded() async {
        // Arrange
        let release = Gate()
        var script = ScriptedSignInBackend.Script()
        script.password = { () async throws(SignInFailure) -> SignedInSession in
            await release.wait()
            throw .wrongCredentials
        }
        let harness = await Self.harness(script, profile: Self.passwordAndSSO)
        let model = harness.model
        model.signIn(user: "ada", password: "pw")
        await model.awaitHeld(at: release)
        model.cancel()

        // Act
        release.open()
        await model.settled()

        // Assert
        #expect(model.state == .choosing(Self.shown(Self.passwordAndSSO), nil))
        #expect(model.discardedResults == 1)
        #expect(harness.accounts.sessions.isEmpty)
    }

    /// After the browser handed back, the page says what the sign-in does: "Finishing sign-in…" while the last requests
    /// run and "Couldn't reach example.org. Trying again…" while one waits to go again; Cancel still works then and
    /// returns to the methods with no notice, and the attempt's late answer is discarded. Both browser ways in (single
    /// sign-on and OAuth) pass the page's observer to the executor.
    @Test(arguments: [BrowserWay.singleSignOn, .oauth])
    func finishingABrowserSignInIsShownAndCancelStopsIt(way: BrowserWay) async throws {
        // Arrange
        let finishing = Gate()
        let retrying = Gate()
        var script = ScriptedSignInBackend.Script()
        let watched: @Sendable (any SignInFinishObserver) async -> Void = { observer in
            await observer.finishing(.finishing)
            await finishing.wait()
            await observer.finishing(.retrying)
            await retrying.wait()
        }
        script.watchedSingleSignOn = { observer async throws(SignInFailure) -> SignedInSession in
            await watched(observer)
            throw .network(.serverUnavailable(status: 502))
        }
        script.watchedOAuth = { observer async throws(OAuthFailure) -> SignedInSession in
            await watched(observer)
            throw .exchange(.serverUnavailable(status: 502))
        }
        let profile = try AuthFixtures.oauthProfile(
            createsAccounts: false, deviceGrant: false,
            legacy: [LoginFlow(type: .password), LoginFlow(type: .sso, identityProviders: [IdentityProvider(id: "github", name: UserText("GitHub"))])])
        let harness = await Self.harness(script, profile: profile)
        let model = harness.model
        let options = Self.shown(profile)
        let context = SetupContext(serverName: "example.org", values: [.server: "example.org"])

        // Act
        switch way {
        case .singleSignOn: model.signIn(singleSignOn: .provider(id: "github", name: UserText("GitHub")))
        case .oauth: model.signInWithOAuth(.signIn)
        }
        await model.awaitHeld(at: finishing)
        let first = model.state
        let firstLine = SetupPages.page(for: first, context: context).parts.compactMap(Self.status(of:))
        finishing.open()
        await model.awaitHeld(at: retrying)
        let second = model.state
        let secondLine = SetupPages.page(for: second, context: context).parts.compactMap(Self.status(of:))
        model.cancel()
        let cancelled = model.state
        retrying.open()
        await model.settled()

        // Assert
        #expect(first == .working(options, .finishing(.finishing)))
        #expect(firstLine == [SetupCopy.finishingSignIn])
        #expect(second == .working(options, .finishing(.retrying)))
        #expect(secondLine == ["Couldn't reach example.org. Trying again…"])
        #expect(cancelled == .choosing(options, nil))
        #expect(model.state == .choosing(options, nil))
        #expect(model.discardedResults == 1)
    }

    /// A single sign-on whose login token the server refuses (403 `M_FORBIDDEN`: it expired while the person sat on the
    /// server's Continue page) says so and offers the browser again (audit test-strength-3, B18), on a server that offers
    /// only single sign-on, where the page used to shake with no words, and on one that also offers passwords, where it
    /// used to say the password was wrong; no line of the page mentions a password.
    @Test(arguments: [false, true])
    func aRefusedSingleSignOnTokenSaysTheSignInTookTooLong(passwordsToo: Bool) async {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.singleSignOn = { () async throws(SignInFailure) -> SignedInSession in throw .wrongCredentials }
        let sso = LoginFlow(type: .sso, identityProviders: [IdentityProvider(id: "google", name: UserText("Google"))])
        let profile = AuthFixtures.legacyProfile(passwordsToo ? [LoginFlow(type: .password), sso] : [sso])
        let harness = await Self.harness(script, profile: profile)
        let model = harness.model
        let choice = SingleSignOnChoice.provider(id: "google", name: UserText("Google"))
        var context = SetupContext(serverName: "example.org", values: [:])
        context.retry = .singleSignOn(choice)

        // Act
        model.signIn(singleSignOn: choice)
        await model.settled()
        let page = SetupPages.page(for: model.state, context: context)
        let lines = page.parts.compactMap { part -> (String, [SetupLink])? in
            switch part {
            case .notice(.weather(let line, let links)): (line, links)
            case .notice(.refusal(let line)): (line, [])
            default: nil
            }
        }

        // Assert
        #expect(model.state == .choosing(Self.shown(profile), .browserSignInExpired))
        #expect(lines.map(\.0) == ["That sign-in took too long. Sign in again."])
        #expect(lines.first?.1.map(\.action) == [.tryAgain])
        #expect(lines.allSatisfy { !$0.0.lowercased().contains("password") })
    }

    /// A page without the password field never hides a notice behind a password sentence it has no field for: a refusal
    /// that reaches it as wrong credentials is said as a weather line, not dropped (audit test-strength-3, B18).
    @Test func aPageWithoutPasswordsSaysEveryNotice() {
        // Arrange
        let profile = AuthFixtures.legacyProfile([LoginFlow(type: .sso, identityProviders: [IdentityProvider(id: "google", name: UserText("Google"))])])
        let context = SetupContext(serverName: "example.org", values: [:])

        // Act
        let page = SetupPages.page(for: .choosing(Self.shown(profile), .wrongCredentials), context: context)
        let lines = page.parts.compactMap { part -> String? in
            if case .notice(.weather(let line, _)) = part { line } else { nil }
        }

        // Assert
        #expect(lines == [AuthCopy.notice(.wrongCredentials)])
    }

    /// The status line a page part shows, if it is one.
    nonisolated private static func status(of part: SetupPart) -> String? {
        if case .notice(.status(let line)) = part { line } else { nil }
    }

    /// Once the server issued a session, cancelling does nothing: the account is created and becomes the result.
    @Test func cancellingWhileTheAccountIsCreatedIsRefused() async throws {
        // Arrange
        let session = try AuthFixtures.session()
        let hold = Gate()
        var script = ScriptedSignInBackend.Script()
        script.password = { session }
        let harness = await Self.harness(
            script, profile: Self.passwordAndSSO, completion: ScriptedAccountCompletion(.success(Self.account), holdingAt: hold))
        let model = harness.model
        let options = Self.shown(Self.passwordAndSSO)
        model.signIn(user: "ada", password: "pw")
        await model.awaitHeld(at: hold)

        // Act
        model.cancel()
        let duringCreation = model.state
        hold.open()
        await model.settled()
        let state = model.state

        // Assert
        #expect(duringCreation == .working(options, .creatingAccount))
        #expect(state == .signedIn(Self.account))
        #expect(harness.accounts.sessions == [session])
    }

    /// Cancelling discovery returns to the empty field.
    @Test func cancellingDiscoveryReturnsToTheServerField() async {
        // Arrange
        let release = Gate()
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in
            await release.wait()
            return .failed(.cancelled)
        }
        let model = SignInModel(
            backend: ScriptedSignInBackend(script), accounts: ScriptedAccountCompletion(.success(Self.account)), deviceName: nil,
            time: ManualTimeSource().timeSource)
        model.submitServer("example.org")
        await model.awaitHeld(at: release)

        // Act
        model.cancel()
        release.open()
        await model.settled()

        // Assert
        #expect(model.state == .askingServer(nil))
        #expect(model.discardedResults == 1)
    }

    /// Plain http on the local network is offered, with the warning flag the sheet shows.
    @Test func localPlainHttpServerIsFlaggedForTheWarning() {
        // Arrange
        let profile = AuthFixtures.legacyProfile([LoginFlow(type: .password)], on: AuthFixtures.localHomeserver)

        // Act
        let options = SignInOptions(profile)

        // Assert
        #expect(options.warnsAboutInsecureConnection)
        #expect(!Self.shown(Self.passwordAndSSO).warnsAboutInsecureConnection)
    }

    /// A server with OAuth and legacy flows beside it whose `m.login.sso` does not prefer OAuth offers the methods of both
    /// APIs, the OAuth capabilities its metadata lists, and one way to create an account: the sign-up page, which takes
    /// the place of the legacy form; without `prompt=create` the legacy form beside the password method instead.
    @Test func oauthWithLegacyFlowsOffersEveryMethodAndTheMetadataCapabilities() throws {
        // Arrange
        let legacy = [LoginFlow(type: .password), LoginFlow(type: .sso)]
        let creating = try AuthFixtures.oauthProfile(createsAccounts: true, deviceGrant: true, legacy: legacy)
        let notCreating = try AuthFixtures.oauthProfile(createsAccounts: false, deviceGrant: false, legacy: legacy)

        // Act
        let options = SignInOptions(creating)
        let withoutSignUp = SignInOptions(notCreating)

        // Assert
        #expect(options.password)
        #expect(options.singleSignOn == [.homeserverChoice])
        #expect(options.oauth?.createsAccounts == true)
        #expect(options.oauth?.signsInWithAnotherDevice == true)
        #expect(options.accountCreation == .oauth)
        #expect(options.guest)
        #expect(withoutSignUp.password)
        #expect(withoutSignUp.oauth?.signsInWithAnotherDevice == false)
        #expect(withoutSignUp.accountCreation == .legacyRegistration)
        #expect(options.controls == [.passwordFields, .singleSignOn(.homeserverChoice), .browser, .oauthSignUp, .anotherDevice])
        #expect(withoutSignUp.controls == [.passwordFields, .legacyRegistration, .singleSignOn(.homeserverChoice), .browser])
    }

    /// matrix.org's own answers (OAuth metadata with sign-up and the device grant; `m.login.password`, `m.login.sso` with
    /// `oauth_aware_preferred` and `m.login.token` beside it, from a server listing up to v1.17) offer only the OAuth path:
    /// Continue in Browser, Create Account through `prompt=create` and Sign in with another device; no password form,
    /// no legacy single sign-on, no legacy registration and no guest.
    @Test func matrixOrgAnswersOfferOnlyTheOAuthPath() throws {
        // Arrange
        let profile = try AuthFixtures.matrixOrgProfile()

        // Act
        let options = SignInOptions(profile)

        // Assert
        #expect(options.oauth?.metadata.issuer == "https://account.matrix.org/")
        #expect(options.oauth?.createsAccounts == true)
        #expect(options.oauth?.signsInWithAnotherDevice == true)
        #expect(options.accountCreation == .oauth)
        #expect(!options.password)
        #expect(options.singleSignOn.isEmpty)
        #expect(!options.guest)
        #expect(options.offersAnything)
        #expect(options.controls == [.browser, .oauthSignUp, .anotherDevice])
    }

    /// A server without the OAuth API whose `m.login.sso` prefers OAuth offers only that single sign-on, as the spec asks
    /// of an OAuth 2.0 aware client: no password form, no legacy registration and no guest; Create Account… opens the
    /// server's own registration page (`/login/sso/redirect` with `action=register`, DESIGN 3.22.5 route 2).
    @Test func legacyServerWhoseSingleSignOnPrefersOAuthOffersOnlyThatFlow() {
        // Arrange
        let profile = AuthFixtures.legacyProfile([LoginFlow(type: .password), AuthFixtures.ssoPreferringOAuth, LoginFlow(type: .token)])

        // Act
        let options = SignInOptions(profile)

        // Assert
        #expect(options.singleSignOn == [.homeserverChoice])
        #expect(!options.password)
        #expect(options.oauth == nil)
        #expect(options.accountCreation == .singleSignOn)
        #expect(!options.guest)
        #expect(options.controls == [.singleSignOn(.homeserverChoice)])
    }

    /// On a server that prefers OAuth no legacy method starts: the password, single sign-on, registration and guest
    /// entry points leave the methods screen as it is and ask the executor for nothing, while the OAuth sign-up runs.
    @Test func serverThatPrefersOAuthStartsNoLegacyMethod() async throws {
        // Arrange
        let session = try AuthFixtures.session()
        var script = ScriptedSignInBackend.Script()
        script.oauth = { session }
        let profile = try AuthFixtures.matrixOrgProfile()
        let harness = await Self.harness(script, profile: profile)
        let model = harness.model
        let methods = model.state

        // Act
        model.signIn(user: "ada", password: "pw")
        model.signIn(singleSignOn: .homeserverChoice)
        model.requestRegistration()
        model.continueAsGuest(name: "Ada")
        let afterLegacy = model.state
        let legacyCalls = harness.backend.calls.count
        model.signInWithOAuth(.signUp)
        await model.settled()
        let state = model.state

        // Assert
        #expect(afterLegacy == methods)
        #expect(legacyCalls == 1)
        #expect(state == .signedIn(Self.account))
        #expect(harness.backend.calls.last == .oauth(.signUp))
        #expect(harness.backend.calls.count == 2)
    }

    /// Where the sign-up page is the way to create an account the legacy form is never handed over, and where the legacy
    /// form is the way the OAuth sign-up never starts.
    @Test func onlyTheOfferedWayToCreateAnAccountStarts() async throws {
        // Arrange
        let legacy = [LoginFlow(type: .password)]
        let signUpPage = await Self.harness(
            ScriptedSignInBackend.Script(), profile: try AuthFixtures.oauthProfile(createsAccounts: true, deviceGrant: false, legacy: legacy))
        let legacyForm = await Self.harness(
            ScriptedSignInBackend.Script(), profile: try AuthFixtures.oauthProfile(createsAccounts: false, deviceGrant: false, legacy: legacy))
        let signUpMethods = signUpPage.model.state
        let legacyMethods = legacyForm.model.state

        // Act
        signUpPage.model.requestRegistration()
        legacyForm.model.signInWithOAuth(.signUp)
        let signUpAfter = signUpPage.model.state
        let legacyAfter = legacyForm.model.state
        legacyForm.model.requestRegistration()

        // Assert
        #expect(signUpAfter == signUpMethods)
        #expect(legacyAfter == legacyMethods)
        #expect(legacyForm.backend.calls == [.discover(.serverName(try ServerName("example.org")))])
        #expect(legacyForm.model.state == .registrationRequested(try #require(Self.options(of: legacyMethods))))
    }

    /// The options of a methods screen.
    private static func options(of state: SignInState) -> SignInOptions? {
        if case .choosing(let options, _) = state {
            return options
        }
        return nil
    }

    /// A single sign-on flow without a provider list sends the user to the server's own page.
    @Test func ssoFlowWithoutProvidersOffersTheServersOwnChoice() {
        // Arrange
        let profile = AuthFixtures.legacyProfile([LoginFlow(type: .sso)])

        // Act
        let options = SignInOptions(profile)

        // Assert
        #expect(options.singleSignOn == [.homeserverChoice])
        #expect(options.singleSignOn.first?.provider == .homeserverChoice)
    }

    /// A legacy server that takes passwords hands over to the registration form and comes back; one that does not never does.
    @Test func registrationIsHandedOverOnlyOnServersThatTakePasswords() async throws {
        // Arrange
        let withPassword = await Self.harness(ScriptedSignInBackend.Script(), profile: Self.passwordAndSSO)
        let ssoOnly = await Self.harness(ScriptedSignInBackend.Script(), profile: AuthFixtures.legacyProfile([LoginFlow(type: .sso)]))

        // Act
        withPassword.model.requestRegistration()
        let handedOver = withPassword.model.state
        withPassword.model.returnFromRegistration()
        let back = withPassword.model.state
        ssoOnly.model.requestRegistration()

        // Assert
        #expect(handedOver == .registrationRequested(Self.shown(Self.passwordAndSSO)))
        #expect(back == .choosing(Self.shown(Self.passwordAndSSO), nil))
        #expect(ssoOnly.model.state == .choosing(SignInOptions(AuthFixtures.legacyProfile([LoginFlow(type: .sso)])), nil))
    }

    /// A server whose password flow comes with an `m.login.token` flow saying `get_login_token: true` takes a code from
    /// another device; with no token flow, or one whose flag is false or absent, the option is off and a code is never
    /// sent. Where it is on, the pasted code is sent once, without the spaces around it, and the session becomes the account.
    @Test func signInCodeIsOfferedOnlyWhenTheTokenFlowAdvertisesGetLoginToken() async throws {
        // Arrange
        let session = try AuthFixtures.session()
        var script = ScriptedSignInBackend.Script()
        script.loginToken = { _ in session }
        let flows: [[LoginFlow]] = [
            [LoginFlow(type: .password)],
            [LoginFlow(type: .password), LoginFlow(type: .token)],
            [LoginFlow(type: .password), LoginFlow(type: .token, getLoginToken: false)],
            [LoginFlow(type: .password), LoginFlow(type: .token, getLoginToken: true)],
        ]
        var harnesses: [SignInHarness] = []
        for list in flows {
            harnesses.append(await Self.harness(script, profile: AuthFixtures.legacyProfile(list)))
        }

        // Act
        for harness in harnesses {
            harness.model.signIn(code: "  syt_code_1234 \n")
        }
        let offering = try #require(harnesses.last)
        await offering.model.settled()
        let ended = offering.model.state

        // Assert
        #expect(flows.map { SignInOptions(AuthFixtures.legacyProfile($0)).acceptsSignInCode } == [false, false, false, true])
        #expect(harnesses.dropLast().allSatisfy { harness in !harness.backend.calls.contains { if case .loginToken = $0 { true } else { false } } })
        #expect(harnesses.dropLast().allSatisfy { if case .choosing(_, nil) = $0.model.state { true } else { false } })
        #expect(offering.backend.calls.filter { if case .loginToken = $0 { true } else { false } } == [.loginToken("syt_code_1234")])
        #expect(ended == .signedIn(Self.account))
        #expect(offering.accounts.sessions == [session])
    }

    /// A server whose single sign-on flow sets `oauth_aware_preferred: true` takes Fabric down the OAuth path only, so its
    /// token flow's `get_login_token: true` does not offer codes and a code is never sent; the same flows without the flag
    /// offer them.
    @Test func signInCodeIsNotOfferedWhereAFlowPrefersOAuth() async throws {
        // Arrange
        let preferred = JSONObject(members: [JSONObject.Member(key: "oauth_aware_preferred", value: .bool(true))])
        let flows: [[LoginFlow]] = [
            [LoginFlow(type: .sso, extensions: preferred), LoginFlow(type: .token, getLoginToken: true)],
            [LoginFlow(type: .sso), LoginFlow(type: .token, getLoginToken: true)],
        ]
        let harness = await Self.harness(ScriptedSignInBackend.Script(), profile: AuthFixtures.legacyProfile(flows[0]))

        // Act
        harness.model.signIn(code: "syt_code_1234")
        let options = flows.map { SignInOptions(AuthFixtures.legacyProfile($0)).acceptsSignInCode }

        // Assert
        #expect(options == [false, true])
        #expect(!harness.backend.calls.contains { if case .loginToken = $0 { true } else { false } })
        #expect(harness.model.state == .choosing(SignInOptions(AuthFixtures.legacyProfile(flows[0])), nil))
    }

    /// A code the server refuses (`M_FORBIDDEN`, classified as wrong credentials) returns to the methods with the
    /// sign-in code's own notice, not the password's.
    @Test func refusedSignInCodeShowsTheCodeRejection() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.loginToken = { (_: String) throws(SignInFailure) -> SignedInSession in throw .wrongCredentials }
        let profile = AuthFixtures.legacyProfile([LoginFlow(type: .token, getLoginToken: true)])
        let harness = await Self.harness(script, profile: profile)

        // Act
        harness.model.signIn(code: "used-code")
        await harness.model.settled()
        let state = harness.model.state

        // Assert
        #expect(state == .choosing(SignInOptions(profile), .signInCodeRejected))
        #expect(SignInOptions(profile).offersAnything)
        #expect(harness.accounts.sessions.isEmpty)
    }

    /// A blank code sends nothing, even where codes are taken: the backend saw only the look-up (and the page's
    /// registration probe, which it counts apart).
    @Test func blankSignInCodeSendsNothing() async throws {
        // Arrange
        let profile = AuthFixtures.legacyProfile([LoginFlow(type: .password), LoginFlow(type: .token, getLoginToken: true)])
        let harness = await Self.harness(ScriptedSignInBackend.Script(), profile: profile)

        // Act
        harness.model.signIn(code: " \n\t ")
        await harness.model.settled()

        // Assert
        #expect(harness.model.state == .choosing(Self.shown(profile), nil))
        #expect(harness.backend.calls == [.discover(.serverName(try ServerName("example.org")))])
    }

    /// A legacy profile listing `flows` and advertising `versions`.
    nonisolated private static func profile(_ flows: [LoginFlow], versions: [String]) -> HomeserverProfile {
        HomeserverProfile(
            baseURL: AuthFixtures.homeserver, identityServer: .none, versions: SupportedVersions(versions: versions), auth: .legacy(LoginFlows(flows: flows)))
    }

    /// Create Account…'s route 2 (DESIGN 3.22.5): a v1.18 server listing `m.login.sso` without `m.login.password` creates
    /// the account in the browser on the server's own page with the sign-up intent (`action=register`), and the
    /// session becomes the account; no registration form is handed over.
    @Test func createAccountInBrowserSignsUpOnTheServersOwnPage() async throws {
        // Arrange
        let session = try AuthFixtures.session()
        var script = ScriptedSignInBackend.Script()
        script.singleSignOn = { session }
        let harness = await Self.harness(script, profile: Self.profile([LoginFlow(type: .sso)], versions: ["v1.18"]))

        // Act
        harness.model.createAccountInBrowser()
        await harness.model.settled()

        // Assert
        #expect(harness.backend.calls.last == .singleSignOn(.homeserverChoice, .signUp))
        #expect(harness.model.state == .signedIn(Self.account))
    }

    /// Route 2 applies to a server whose `m.login.sso` prefers OAuth whatever its version, and to one listing
    /// `m.login.sso` without `m.login.password` only from v1.18, the version that added `action`; a server that also
    /// takes passwords, or lists no `m.login.sso`, never takes it.
    @Test func singleSignOnRegistrationNeedsV118WithoutAPassword() {
        // Arrange
        let sso = LoginFlow(type: .sso)
        let password = LoginFlow(type: .password)
        let cases: [([LoginFlow], [String], Bool)] = [
            ([sso], ["v1.18"], true),
            ([sso], ["v1.11", "v1.17"], false),
            ([sso, password], ["v1.18"], false),
            ([password], ["v1.18"], false),
            ([AuthFixtures.ssoPreferringOAuth], ["v1.11"], true),
        ]

        // Act
        let applies = cases.map { flows, versions, _ in
            SingleSignOnRegistration.applies(flows: LoginFlows(flows: flows), versions: SupportedVersions(versions: versions))
        }

        // Assert
        #expect(applies == cases.map(\.2))
        #expect(SingleSignOnRegistration.applies(flows: nil, versions: SupportedVersions(versions: ["v1.18"])) == false)
    }

    /// Use Anyway of the callout (DESIGN 3.22.4): a server whose `.well-known` could not be read is looked up at its own
    /// address, `https://<server name>`, so the callout does not come back; the Matrix ID step 1 gave stays, so the
    /// method page still names it.
    @Test func useServerAnywayLooksTheServerUpAtItsOwnAddress() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { input in
            if case .url = input { .ready(Self.passwordAndSSO) } else { .prompt(.wellKnownUnavailable(.serverUnavailable(status: 503))) }
        }
        let backend = ScriptedSignInBackend(script)
        let model = SignInModel(backend: backend, accounts: ScriptedAccountCompletion(.success(Self.account)), deviceName: nil, time: ManualTimeSource().timeSource)
        model.submitServer("@noor:example.org")
        await model.settled()
        let prompted = model.state

        // Act
        model.useServerAnyway()
        await model.settled()

        // Assert
        #expect(prompted == .confirmingServer(.wellKnownUnavailable(.serverUnavailable(status: 503))))
        #expect(model.state == .choosing(Self.shown(Self.passwordAndSSO), nil))
        #expect(backend.calls.contains(.discover(.url(try HomeserverURL(validating: "https://example.org")))))
        #expect(model.enteredUser == (try UserId("@noor:example.org")))
        #expect(model.serverName == "example.org")
    }

    /// Change clears the callout or the look-up's problem and asks for the server again; on any other page it does
    /// nothing.
    @Test func changeServerClearsTheCalloutAndTheProblem() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { input in
            switch input {
            case .serverName(let name) where name.rawValue == "broken.org": .failed(.identityServerInvalid)
            default: .prompt(.wellKnownInvalid)
            }
        }
        let model = SignInModel(
            backend: ScriptedSignInBackend(script), accounts: ScriptedAccountCompletion(.success(Self.account)), deviceName: nil,
            time: ManualTimeSource().timeSource)
        model.submitServer("example.org")
        await model.settled()
        let prompted = model.state

        // Act
        model.changeServer()
        let afterCallout = model.state
        model.submitServer("broken.org")
        await model.settled()
        let failed = model.state
        model.changeServer()
        let afterProblem = model.state
        model.changeServer()

        // Assert
        #expect(prompted == .confirmingServer(.wellKnownInvalid))
        #expect(afterCallout == .askingServer(nil))
        #expect(failed == .askingServer(.discovery(.identityServerInvalid)))
        #expect(afterProblem == .askingServer(nil))
        #expect(model.state == .askingServer(nil))
    }
}

/// A model with the scripted backend and account completion it runs against.
@MainActor
private struct SignInHarness {
    /// The model under test.
    let model: SignInModel
    /// What the model asked the backend.
    let backend: ScriptedSignInBackend
    /// The sessions the model completed.
    let accounts: ScriptedAccountCompletion
}

/// The browser ways into a sign-in.
enum BrowserWay: Sendable {
    /// Single sign-on (`m.login.sso`).
    case singleSignOn
    /// OAuth 2.0.
    case oauth
}
