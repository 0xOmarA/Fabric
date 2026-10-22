import FabricAPI
import FabricCore
import FabricJSON
import Testing

@testable import FabricAccount
@testable import FabricUI

/// `SignInModel`: discovery, the offered methods, each way of signing in, and every way an attempt can end.
@MainActor
struct SignInModelTests {
    /// The account every successful scenario creates.
    private static let account = try! AccountKey("0123456789abcdef0123456789abcdef")

    /// A model over `script`, creating `account` for every session, with the methods screen already shown for `profile`.
    private static func harness(
        _ script: ScriptedSignInBackend.Script, profile: HomeserverProfile, completion: ScriptedAccountCompletion? = nil
    ) async -> SignInHarness {
        var script = script
        script.discovery = { _ in .ready(profile) }
        let backend = ScriptedSignInBackend(script)
        let accounts = completion ?? ScriptedAccountCompletion(.success(account))
        let model = SignInModel(backend: backend, accounts: accounts, deviceName: "Fabric on this Mac")
        model.submitServer("example.org")
        _ = await awaitState(of: model) { if case .choosing = $0 { true } else { false } }
        return SignInHarness(model: model, backend: backend, accounts: accounts)
    }

    /// Both password and single sign-on of the fixture server.
    nonisolated private static let passwordAndSSO = AuthFixtures.legacyProfile([
        LoginFlow(type: .password),
        LoginFlow(type: .sso, identityProviders: [IdentityProvider(id: "github", name: UserText("GitHub"))]),
    ])

    /// A server name leads through discovery to the methods the server offers.
    @Test(.timeLimit(.minutes(1))) func serverNameShowsTheMethodsTheServerOffers() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordAndSSO) }
        let backend = ScriptedSignInBackend(script)
        let model = SignInModel(backend: backend, accounts: ScriptedAccountCompletion(.success(Self.account)), deviceName: nil)

        // Act
        model.submitServer("  example.org ")
        let state = await awaitState(of: model) { if case .choosing = $0 { true } else { false } }

        // Assert
        let expected = SignInOptions(Self.passwordAndSSO)
        #expect(state == .choosing(expected, nil))
        #expect(expected.password)
        #expect(expected.singleSignOn == [.provider(id: "github", name: UserText("GitHub"))])
        #expect(backend.calls == [.discover(.serverName(try ServerName("example.org")))])
    }

    /// An empty field is reported without any request.
    @Test func emptyServerFieldShowsTheEntryProblemWithoutARequest() {
        // Arrange
        let backend = ScriptedSignInBackend(ScriptedSignInBackend.Script())
        let model = SignInModel(backend: backend, accounts: ScriptedAccountCompletion(.success(Self.account)), deviceName: nil)

        // Act
        model.submitServer("   ")

        // Assert
        #expect(model.state == .askingServer(.entry(.empty)))
        #expect(backend.calls.isEmpty)
    }

    /// A prompt outcome asks for confirmation, and the corrected address is looked up as a URL.
    @Test(.timeLimit(.minutes(1))) func unusableDiscoveryDataAsksForTheAddressAndRetriesWithTheCorrection() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { input in
            if case .url = input { .ready(Self.passwordAndSSO) } else { .prompt(.wellKnownInvalid) }
        }
        let backend = ScriptedSignInBackend(script)
        let model = SignInModel(backend: backend, accounts: ScriptedAccountCompletion(.success(Self.account)), deviceName: nil)
        model.submitServer("example.org")
        let prompted = await awaitState(of: model) { if case .confirmingServer = $0 { true } else { false } }

        // Act
        model.submitServer("https://matrix.example.org")
        let ready = await awaitState(of: model) { if case .choosing = $0 { true } else { false } }

        // Assert
        #expect(prompted == .confirmingServer(.wellKnownInvalid))
        #expect(ready == .choosing(SignInOptions(Self.passwordAndSSO), nil))
        #expect(backend.calls.last == .discover(.url(try HomeserverURL(validating: "https://matrix.example.org"))))
    }

    /// A server that is not a usable homeserver returns to the field with the specific problem.
    @Test(.timeLimit(.minutes(1))) func failedDiscoveryReturnsToTheFieldWithItsProblem() async {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .failed(.unsupportedVersions(AuthFixtures.versions)) }
        let model = SignInModel(
            backend: ScriptedSignInBackend(script), accounts: ScriptedAccountCompletion(.success(Self.account)), deviceName: nil)

        // Act
        model.submitServer("example.org")
        let state = await awaitState(of: model) { if case .askingServer = $0 { true } else { false } }

        // Assert
        #expect(state == .askingServer(.discovery(.unsupportedVersions(AuthFixtures.versions))))
    }

    /// A server whose profile offers no method at all never shows an empty methods screen.
    @Test(.timeLimit(.minutes(1))) func serverOfferingNoMethodReturnsToTheFieldAsNoSignInMethods() async {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(AuthFixtures.legacyProfile([])) }
        let model = SignInModel(
            backend: ScriptedSignInBackend(script), accounts: ScriptedAccountCompletion(.success(Self.account)), deviceName: nil)

        // Act
        model.submitServer("example.org")
        let state = await awaitState(of: model) { if case .askingServer = $0 { true } else { false } }

        // Assert
        #expect(state == .askingServer(.discovery(.noSignInMethods)))
    }

    /// A password sign-in creates the account from the session and finishes.
    @Test(.timeLimit(.minutes(1))) func passwordSignInCreatesTheAccountFromItsSession() async throws {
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
        let state = await awaitState(of: model) { if case .signedIn = $0 { true } else { false } }

        // Assert
        #expect(state == .signedIn(Self.account))
        #expect(accounts.sessions == [session])
        #expect(backend.calls.last == .password(.user("ada")))
    }

    /// An email address in the name field signs in with the third-party identifier of the spec's canonical form
    /// (trimmed, case-folded), not as a user name the server can never match.
    @Test(.timeLimit(.minutes(1))) func emailEntrySignsInWithAThirdPartyIdentifier() async {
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

    /// A phone number in international form signs in as an `msisdn` third-party identifier of its digits alone,
    /// whatever separators it was typed with; a `+` followed by too few digits or by letters stays a user name.
    @Test(.timeLimit(.minutes(1))) func phoneEntrySignsInWithAnMsisdnIdentifier() async {
        // Arrange
        let harness = await Self.harness(ScriptedSignInBackend.Script(), profile: Self.passwordAndSSO)

        // Act
        let identifiers = await Self.identifiers(sentFor: ["+44 7700 900000", "+1 (555) 010-9999", "+1234567", "+44abc12345678"], by: harness)

        // Assert
        #expect(
            identifiers == [
                .thirdParty(medium: "msisdn", address: "447700900000", extensions: JSONObject()),
                .thirdParty(medium: "msisdn", address: "15550109999", extensions: JSONObject()),
                .user("+1234567"), .user("+44abc12345678"),
            ])
    }

    /// A Matrix ID and a bare local part stay `m.id.user` identifiers, sent as typed.
    @Test(.timeLimit(.minutes(1))) func matrixIdAndLocalpartStayUserIdentifiers() async {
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
            _ = await awaitState(of: harness.model) { if case .choosing(_, .some) = $0 { true } else { false } }
            if case .password(let identifier) = harness.backend.calls.last {
                sent.append(identifier)
            }
        }
        return sent
    }

    /// A rejected password returns to the methods with the credentials notice, ready for another try.
    @Test(.timeLimit(.minutes(1))) func wrongPasswordReturnsToTheMethodsWithTheCredentialsNotice() async {
        // Arrange
        let script = ScriptedSignInBackend.Script()
        let harness = await Self.harness(script, profile: Self.passwordAndSSO)
        let model = harness.model
        let accounts = harness.accounts

        // Act
        model.signIn(user: "ada", password: "wrong")
        let state = await awaitState(of: model) { if case .choosing(_, let notice) = $0 { notice != nil } else { false } }

        // Assert
        #expect(state == .choosing(SignInOptions(Self.passwordAndSSO), .wrongCredentials))
        #expect(accounts.sessions.isEmpty)
    }

    /// Closing the browser sheet is the user's choice: the methods return with no notice.
    @Test(.timeLimit(.minutes(1))) func closingTheBrowserSheetReturnsToTheMethodsWithoutANotice() async {
        // Arrange
        let script = ScriptedSignInBackend.Script()
        let harness = await Self.harness(script, profile: Self.passwordAndSSO)
        let model = harness.model
        let backend = harness.backend

        // Act
        model.signIn(singleSignOn: .provider(id: "github", name: UserText("GitHub")))
        let state = await awaitState(of: model) { if case .working = $0 { false } else { true } }

        // Assert
        #expect(state == .choosing(SignInOptions(Self.passwordAndSSO), nil))
        #expect(backend.calls.last == .singleSignOn(.identityProvider("github")))
    }

    /// A server that signed the user in but whose account cannot be created locally says so and offers the methods again.
    @Test(.timeLimit(.minutes(1))) func accountCreationFailureReturnsToTheMethodsWithItsNotice() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        let session = try AuthFixtures.session()
        script.password = { session }
        let completion = ScriptedAccountCompletion(.failure(.identifiers))
        let harness = await Self.harness(script, profile: Self.passwordAndSSO, completion: completion)
        let model = harness.model

        // Act
        model.signIn(user: "ada", password: "pw")
        let state = await awaitState(of: model) { if case .choosing(_, let notice) = $0 { notice != nil } else { false } }

        // Assert
        #expect(state == .choosing(SignInOptions(Self.passwordAndSSO), .accountNotCreated(.identifiers)))
        #expect(completion.sessions == [session])
    }

    /// OAuth sign-up passes the sign-up intent and the server's metadata to the executor.
    @Test(.timeLimit(.minutes(1))) func oauthSignUpRunsTheSignUpIntentAndFinishes() async throws {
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
        let state = await awaitState(of: model) { if case .signedIn = $0 { true } else { false } }

        // Assert
        #expect(state == .signedIn(Self.account))
        #expect(backend.calls.last == .oauth(.signUp))
    }

    /// A method the server does not offer cannot be started: nothing is sent and the state does not change.
    @Test(.timeLimit(.minutes(1))) func startingAMethodTheServerDoesNotOfferDoesNothing() async throws {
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
    @Test(.timeLimit(.minutes(1))) func deviceGrantShowsItsCodeThenSignsInWhenApproved() async throws {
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
        let showing = await awaitState(of: model) { if case .showingDeviceGrant = $0 { true } else { false } }
        await approved.open()
        let done = await awaitState(of: model) { if case .signedIn = $0 { true } else { false } }

        // Assert
        #expect(showing == .showingDeviceGrant(SignInOptions(profile), prompt))
        #expect(done == .signedIn(Self.account))
    }

    /// A session that arrives after the user cancelled still becomes an account, so no device is orphaned.
    @Test(.timeLimit(.minutes(1))) func sessionArrivingAfterCancelStillBecomesAnAccount() async throws {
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
        _ = await awaitState(of: model) { if case .working = $0 { true } else { false } }
        model.cancel()

        // Act
        await release.open()
        let state = await awaitState(of: model) { if case .signedIn = $0 { true } else { false } }

        // Assert
        #expect(state == .signedIn(Self.account))
        #expect(harness.accounts.sessions == [session])
    }

    /// A failure that arrives after the user cancelled is discarded and shows nothing.
    @Test(.timeLimit(.minutes(1))) func failureArrivingAfterCancelIsDiscarded() async {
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
        _ = await awaitState(of: model) { if case .working = $0 { true } else { false } }
        model.cancel()

        // Act
        await release.open()
        await yieldUntil { model.discardedResults >= 1 }

        // Assert
        #expect(model.state == .choosing(SignInOptions(Self.passwordAndSSO), nil))
        #expect(harness.accounts.sessions.isEmpty)
    }

    /// Once the server issued a session, cancelling does nothing: the account is created and becomes the result.
    @Test(.timeLimit(.minutes(1))) func cancellingWhileTheAccountIsCreatedIsRefused() async throws {
        // Arrange
        let session = try AuthFixtures.session()
        let hold = Gate()
        var script = ScriptedSignInBackend.Script()
        script.password = { session }
        let harness = await Self.harness(
            script, profile: Self.passwordAndSSO, completion: ScriptedAccountCompletion(.success(Self.account), holdingAt: hold))
        let model = harness.model
        let options = SignInOptions(Self.passwordAndSSO)
        model.signIn(user: "ada", password: "pw")
        _ = await awaitState(of: model) { $0 == .working(options, .creatingAccount) }
        await yieldUntil { harness.accounts.sessions.count == 1 }

        // Act
        model.cancel()
        let duringCreation = model.state
        await hold.open()
        let state = await awaitState(of: model) { if case .signedIn = $0 { true } else { false } }

        // Assert
        #expect(duringCreation == .working(options, .creatingAccount))
        #expect(state == .signedIn(Self.account))
        #expect(harness.accounts.sessions == [session])
    }

    /// Cancelling discovery returns to the empty field.
    @Test(.timeLimit(.minutes(1))) func cancellingDiscoveryReturnsToTheServerField() async {
        // Arrange
        let release = Gate()
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in
            await release.wait()
            return .failed(.cancelled)
        }
        let model = SignInModel(
            backend: ScriptedSignInBackend(script), accounts: ScriptedAccountCompletion(.success(Self.account)), deviceName: nil)
        model.submitServer("example.org")

        // Act
        model.cancel()
        await release.open()
        await yieldUntil { model.discardedResults >= 1 }

        // Assert
        #expect(model.state == .askingServer(nil))
    }

    /// Plain http on the local network is offered, with the warning flag the sheet shows.
    @Test func localPlainHttpServerIsFlaggedForTheWarning() {
        // Arrange
        let profile = AuthFixtures.legacyProfile([LoginFlow(type: .password)], on: AuthFixtures.localHomeserver)

        // Act
        let options = SignInOptions(profile)

        // Assert
        #expect(options.warnsAboutInsecureConnection)
        #expect(!SignInOptions(Self.passwordAndSSO).warnsAboutInsecureConnection)
    }

    /// A server with OAuth and legacy flows beside it offers both, and OAuth capabilities follow its metadata.
    @Test func oauthWithLegacyFlowsOffersEveryMethodAndTheMetadataCapabilities() throws {
        // Arrange
        let profile = try AuthFixtures.oauthProfile(createsAccounts: true, deviceGrant: true, legacy: [LoginFlow(type: .password)])

        // Act
        let options = SignInOptions(profile)

        // Assert
        #expect(options.password)
        #expect(options.oauth?.createsAccounts == true)
        #expect(options.oauth?.signsInWithAnotherDevice == true)
        #expect(options.singleSignOn.isEmpty)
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
    @Test(.timeLimit(.minutes(1))) func registrationIsHandedOverOnlyOnServersThatTakePasswords() async throws {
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
        #expect(handedOver == .registrationRequested(SignInOptions(Self.passwordAndSSO)))
        #expect(back == .choosing(SignInOptions(Self.passwordAndSSO), nil))
        #expect(ssoOnly.model.state == .choosing(SignInOptions(AuthFixtures.legacyProfile([LoginFlow(type: .sso)])), nil))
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
