import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Signing in through the system browser sheet with the app as it ships, against tuwunel whose identity provider is the
/// stand-in for Google (`StandInIdentityProvider`): legacy single sign-on (`m.login.sso` then `m.login.token`) and the
/// OAuth 2.0 API through tuwunel's OAuth server, which sends the browser on to the same provider, as a company server
/// that signs people in with Google does.
///
/// What is real: the app (sign-in pages, model, `SignInFlows`, the shipping `SystemWebAuthenticator`, account creation,
/// runtime, sync), tuwunel (its `GET /login`, SSO redirect, grant cookie and state checks, code exchange with the
/// provider, user registration, login token, `POST /login`; its OAuth metadata, client registration, authorisation,
/// approval page, PKCE code exchange, refresh grant and `whoami`) and every HTTP exchange between them. What stands in:
/// the identity provider (a local OpenID Connect provider whose account chooser is the "Google" page), the system sheet
/// (`TestSheet`, ended by the test) and the person in it (`StandInBrowser`, which submits the pages' forms and runs no
/// script). So these tests are the oracle for what the app and the homeserver do; the sheet itself, the consent alert
/// before it, LaunchServices and WebKit's cookie rules are the real-bundle row's (A3).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct BrowserSignInCapabilityTests {
    /// A server that offers only Google (no password, no OAuth API): the methods page draws one button, "Google", and no
    /// account or password field. Pressing it opens the sheet on tuwunel's redirect for that provider with Fabric's SSO
    /// callback, carrying a fresh attempt identifier, and `action=login`; the person continues as Ada on the provider's
    /// page; tuwunel exchanges the provider's code, registers Ada's Matrix user and redirects to the callback with a login
    /// token, which the app sends once in `POST /login` (`m.login.token`). The window shows Ada's account, and it syncs:
    /// Bob's invitation, sent after the sign-in, appears in her list. The provider answered each step once, in order.
    @Test func googleIsTheOnlyMethodOfAServerWithoutPasswordsAndSignsInThroughTheSheet() async throws {
        try await Self.withProvider(providers: [.google], password: .notOffered) { google, scenario in
            // Arrange
            let ada = StandInAccount.named("ada-\(scenario.server.tenant.naming.tag)")
            try await google.addAccount(ada, to: .google)
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let sheet = TestSheet()
            let app = try await scenario.launchApp(sheet: sheet)
            let flow = try await app.continueToMethods()
            let page = await app.drawnPage(of: flow)
            let mark = try await app.listener.logMark()
            let providerMark = try await google.log().next

            // Act
            try await app.press("Google", on: flow, sheet: sheet)
            let address = try sheet.openAddress()
            let callback = try await StandInBrowser().run(address, choosing: .account(ada)).callback()
            await app.act { sheet.returnCallback(callback) }
            let session = try await app.signedInSession()
            let user = try ada.matrixUser(on: scenario.server.tenant.serverName)
            let room = try await scenario.server.createRoom(as: bob.account, CapabilityRoomSetup(name: "Welcome", invite: [user]))
            try await app.settle("Bob's invitation in Ada's list") { session.listModel.content.items.contains { $0.id == room } }
            let logins = try await app.listener.log(since: mark).filter { $0.method == "POST" && $0.path == Self.loginPath }
            let provider = try await google.log(since: providerMark).entries.filter { $0.endpoint != "discovery" }

            // Assert
            #expect(Self.methods(of: page) == ["Google"])
            #expect(!Self.hasFields(page))
            #expect(address.path() == "/_matrix/client/v3/login/sso/redirect/\(StandInProvider.google.clientID)")
            #expect(Self.query("action", of: address) == "login")
            let redirect = try #require(Self.query("redirectUrl", of: address))
            #expect(redirect.hasPrefix("\(BuildIdentity.channel.bundleIdentifier):/sso/callback?attempt="))
            #expect(Self.attempt(in: redirect) != nil)
            #expect(Self.attempt(in: callback.absoluteString) == Self.attempt(in: redirect))
            #expect(Self.query("loginToken", of: callback) != nil)
            #expect(logins.map(\.status) == [200])
            #expect(session.surface.account.userId == user)
            #expect(provider.map(\.endpoint) == ["authorize", "decide", "token", "userinfo"])
            #expect(provider.allSatisfy { $0.error == nil })
        }
    }

    /// The person closes the sheet without signing in: the methods page shows again with no notice, nothing reaches
    /// `POST /login` and no account exists. Pressing Google again opens a new sheet, which signs in.
    @Test func closingTheSheetReturnsToTheMethodsAndTheNextAttemptSignsIn() async throws {
        let google = try await StandInIdentityProvider.shared()
        let configuration = try await google.configuration(providers: [.google], password: .notOffered)
        try await CapabilityScenario.run(configuration: configuration) { scenario in
            // Arrange
            let ada = StandInAccount.named("ada-\(scenario.server.tenant.naming.tag)")
            try await google.addAccount(ada, to: .google)
            let sheet = TestSheet()
            let app = try await scenario.launchApp(sheet: sheet)
            let flow = try await app.continueToMethods()
            let mark = try await app.listener.logMark()

            // Act
            try await app.press("Google", on: flow, sheet: sheet)
            await app.act { sheet.close() }
            try await app.settle("the methods page again") { app.methodsShown(by: flow) != nil }
            let afterClosing = app.methodsShown(by: flow)
            let loginsAfterClosing = try await app.listener.log(since: mark).filter { $0.path == Self.loginPath }.count
            try await app.press("Google", on: flow, sheet: sheet)
            let callback = try await StandInBrowser().run(try sheet.openAddress(), choosing: .account(ada)).callback()
            await app.act { sheet.returnCallback(callback) }
            let session = try await app.signedInSession()

            // Assert
            #expect(afterClosing == MethodsShown(notice: nil))
            #expect(loginsAfterClosing == 0)
            #expect(sheet.opened.count == 2)
            #expect(session.surface.account.userId == (try ada.matrixUser(on: scenario.server.tenant.serverName)))
        }
    }

    /// While the sheet is open the page offers Cancel; pressing it closes the sheet (the app cancels the browser
    /// session, so no browser window stays open for an attempt that can no longer finish), returns to the methods with no
    /// notice and leaves nothing waiting: pressing Google again opens a new sheet, which signs in.
    @Test func cancelOnThePageClosesTheSheetAndTheNextAttemptSignsIn() async throws {
        let google = try await StandInIdentityProvider.shared()
        let configuration = try await google.configuration(providers: [.google], password: .notOffered)
        try await CapabilityScenario.run(configuration: configuration) { scenario in
            // Arrange
            let ada = StandInAccount.named("ada-\(scenario.server.tenant.naming.tag)")
            try await google.addAccount(ada, to: .google)
            let sheet = TestSheet()
            let app = try await scenario.launchApp(sheet: sheet)
            let flow = try await app.continueToMethods()
            try await app.press("Google", on: flow, sheet: sheet)
            let busy = await app.drawnPage(of: flow)

            // Act
            let cancel = try #require(busy.footer.leading)
            await app.act { flow.perform(cancel.action) }
            try await app.settle("the methods page after Cancel") { app.methodsShown(by: flow) != nil }
            let afterCancel = app.methodsShown(by: flow)
            let stillOpen = sheet.isOpen
            try await app.press("Google", on: flow, sheet: sheet)
            let callback = try await StandInBrowser().run(try sheet.openAddress(), choosing: .account(ada)).callback()
            await app.act { sheet.returnCallback(callback) }
            let session = try await app.signedInSession()

            // Assert
            #expect(cancel.action == .cancel)
            #expect(sheet.closedByApp == 1)
            #expect(!stillOpen)
            #expect(afterCancel == MethodsShown(notice: nil))
            #expect(sheet.opened.count == 2)
            #expect(session.surface.account.userId == (try ada.matrixUser(on: scenario.server.tenant.serverName)))
        }
    }

    /// The person cancels on the provider's page: the provider redirects to tuwunel with `access_denied`, tuwunel shows
    /// its error and never redirects to the app, so the sheet stays on that page until the person closes it. The app
    /// then shows the methods page with no notice; no token was asked of the provider and nothing reached `POST /login`.
    @Test func cancellingOnTheProvidersPageSignsNothingIn() async throws {
        try await Self.withProvider(providers: [.google], password: .notOffered) { google, scenario in
            // Arrange
            let ada = StandInAccount.named("ada-\(scenario.server.tenant.naming.tag)")
            try await google.addAccount(ada, to: .google)
            let sheet = TestSheet()
            let app = try await scenario.launchApp(sheet: sheet)
            let flow = try await app.continueToMethods()
            let mark = try await app.listener.logMark()
            let providerMark = try await google.log().next

            // Act
            try await app.press("Google", on: flow, sheet: sheet)
            let landing = try await StandInBrowser().run(try sheet.openAddress(), choosing: .cancel)
            await app.act { sheet.close() }
            try await app.settle("the methods page again") { app.methodsShown(by: flow) != nil }
            let provider = try await google.log(since: providerMark).entries.filter { $0.endpoint != "discovery" }
            let logins = try await app.listener.log(since: mark).filter { $0.path == Self.loginPath }

            // Assert
            guard case .page(let status, _, _) = landing else {
                Issue.record("the refusal reached the app: \(landing)")
                return
            }
            #expect(status == 403)
            #expect(provider.map(\.endpoint) == ["authorize", "decide"])
            #expect(provider.last?.error == "access_denied")
            #expect(logins.isEmpty)
            #expect(app.methodsShown(by: flow) == MethodsShown(notice: nil))
            #expect(app.composition.window?.session == nil)
        }
    }

    /// A server that lists two providers and the password: the methods page draws a button per provider, in the
    /// server's order and by the names it gave, then the password fields. "Work Directory" opens that provider's redirect
    /// and its own page, and the person's account there signs in; Google's page is never shown.
    @Test func eachListedProviderIsOfferedByNameAndTheChosenOneSignsIn() async throws {
        try await Self.withProvider(providers: [.google, .workDirectory], password: .offered) { stand, scenario in
            // Arrange
            let grace = StandInAccount.named("grace-\(scenario.server.tenant.naming.tag)", givenName: "Grace", familyName: "Hopper")
            try await stand.addAccount(grace, to: .workDirectory)
            let sheet = TestSheet()
            let app = try await scenario.launchApp(sheet: sheet)
            let flow = try await app.continueToMethods()
            let page = await app.drawnPage(of: flow)
            let providerMark = try await stand.log().next

            // Act
            try await app.press("Work Directory", on: flow, sheet: sheet)
            let address = try sheet.openAddress()
            let callback = try await StandInBrowser().run(address, choosing: .account(grace)).callback()
            await app.act { sheet.returnCallback(callback) }
            let session = try await app.signedInSession()
            let issuers = try await stand.log(since: providerMark).entries.filter { $0.endpoint == "authorize" }.map(\.issuer)

            // Assert
            #expect(Self.methods(of: page) == ["Google", "Work Directory"])
            #expect(Self.hasFields(page))
            #expect(address.path() == "/_matrix/client/v3/login/sso/redirect/\(StandInProvider.workDirectory.clientID)")
            #expect(sheet.opened.map(\.url) == [address])
            #expect(issuers == ["work"])
            #expect(session.surface.account.userId == (try grace.matrixUser(on: scenario.server.tenant.serverName)))
        }
    }

    /// Gives a test its own provider log so it can assert which requests reached every issuer on its server.
    private static func withProvider(
        providers: [StandInProvider], password: PasswordLogin, test: String = #function, file: String = #fileID,
        _ body: (StandInIdentityProvider, CapabilityScenario) async throws -> Void
    ) async throws {
        let stand = try await StandInIdentityProvider.launch()
        do {
            let configuration = try await stand.configuration(providers: providers, password: password)
            try await CapabilityScenario.run(test: test, file: file, configuration: configuration) { scenario in
                try await body(stand, scenario)
            }
        } catch {
            await stand.stop()
            throw error
        }
        await stand.stop()
    }

    /// While the sheet waits, a callback that is not this attempt's never signs in: Ada's own earlier callback, whose
    /// login token was already spent on another Mac, arriving again in the sheet (a replay), and a callback of Fabric's
    /// scheme that another process opens with the app, naming an attempt that is not the waiting one (an unsolicited
    /// login). Neither reaches `POST /login`; the sheet the person uses stays open and still signs her in.
    @Test func aReplayedOrUnsolicitedCallbackIsNeverExchanged() async throws {
        let google = try await StandInIdentityProvider.shared()
        let configuration = try await google.configuration(providers: [.google], password: .notOffered)
        try await CapabilityScenario.run(configuration: configuration) { scenario in
            // Arrange
            let tag = scenario.server.tenant.naming.tag
            let ada = StandInAccount.named("ada-\(tag)")
            let eve = StandInAccount.named("eve-\(tag)", givenName: "Eve", familyName: "Example")
            try await google.addAccount(ada, to: .google)
            try await google.addAccount(eve, to: .google)
            let firstSheet = TestSheet()
            let first = try await scenario.launchApp(sheet: firstSheet)
            let firstFlow = try await first.continueToMethods()
            try await first.press("Google", on: firstFlow, sheet: firstSheet)
            let spent = try await StandInBrowser().run(try firstSheet.openAddress(), choosing: .account(ada)).callback()
            await first.act { firstSheet.returnCallback(spent) }
            _ = try await first.signedInSession()
            let sheet = TestSheet()
            let app = try await scenario.launchApp(sheet: sheet)
            let flow = try await app.continueToMethods()
            try await app.press("Google", on: flow, sheet: sheet)
            let waiting = try #require(Self.query("redirectUrl", of: try sheet.openAddress()).flatMap(Self.attempt(in:)))
            let firstAddress = try #require(firstSheet.opened.first?.url)
            let unsolicitedToken = try await StandInBrowser().run(firstAddress, choosing: .account(eve)).callback()
            let mark = try await app.listener.logMark()

            // Act
            await app.act { sheet.returnCallback(spent) }
            try await app.settle("the sheet open again after the replay") { sheet.isOpen && sheet.opened.count == 2 }
            await app.open(urls: [unsolicitedToken])
            try await app.settle("the waiting sheet") { sheet.isOpen }
            let afterBoth = try await app.listener.log(since: mark).filter { $0.path == Self.loginPath }.count
            let callback = try await StandInBrowser().run(try sheet.openAddress(), choosing: .account(ada)).callback()
            await app.act { sheet.returnCallback(callback) }
            let session = try await app.signedInSession()

            // Assert
            #expect(Self.attempt(in: unsolicitedToken.absoluteString) != waiting)
            #expect(afterBoth == 0)
            #expect(sheet.opened.count == 2)
            #expect(sheet.closedByApp == 0)
            #expect(session.surface.account.userId == (try ada.matrixUser(on: scenario.server.tenant.serverName)))
        }
    }

    /// The person quits Fabric while the sheet is open: the app closes the sheet and quits. On the next launch on the
    /// same Mac the sign-in page shows; the browser's callback, which the dead attempt never received, arrives while the
    /// server's methods are shown (a browser outside the app handing it over late) and is never exchanged, although its
    /// login token is still good at the server; signing in from the methods page works. Nothing of the first attempt is
    /// kept, so a sign-in "resumes" after a quit only from the start.
    @Test func quittingWithTheSheetOpenQuitsAndTheNextLaunchSignsInAfresh() async throws {
        let google = try await StandInIdentityProvider.shared()
        let configuration = try await google.configuration(providers: [.google], password: .notOffered)
        try await CapabilityScenario.run(configuration: configuration) { scenario in
            // Arrange
            let ada = StandInAccount.named("ada-\(scenario.server.tenant.naming.tag)")
            try await google.addAccount(ada, to: .google)
            let mac = try CapabilityMac()
            let firstSheet = TestSheet()
            let first = try await scenario.launchApp(on: mac, sheet: firstSheet)
            let firstFlow = try await first.continueToMethods()
            try await first.press("Google", on: firstFlow, sheet: firstSheet)
            let orphan = try await StandInBrowser().run(try firstSheet.openAddress(), choosing: .account(ada)).callback()

            // Act
            try await first.quit()
            let closedAtQuit = firstSheet.closedByApp
            let sheet = TestSheet()
            let app = try await scenario.launchApp(on: mac, sheet: sheet)
            let methods = try await app.continueToMethods()
            let mark = try await app.listener.logMark()
            await app.open(urls: [orphan])
            try await app.settle("the orphan callback handled") { app.methodsShown(by: methods) != nil }
            let rested = app.methodsShown(by: methods)
            let orphanLogins = try await app.listener.log(since: mark).filter { $0.path == Self.loginPath }.count
            try await app.press("Google", on: methods, sheet: sheet)
            let callback = try await StandInBrowser().run(try sheet.openAddress(), choosing: .account(ada)).callback()
            await app.act { sheet.returnCallback(callback) }
            let session = try await app.signedInSession()

            // Assert
            #expect(closedAtQuit == 1)
            #expect(rested == MethodsShown(notice: nil))
            #expect(orphanLogins == 0)
            #expect(sheet.opened.count == 1)
            #expect(session.surface.account.userId == (try ada.matrixUser(on: scenario.server.tenant.serverName)))
        }
    }

    // MARK: OAuth 2.0

    /// A server whose OAuth server signs people in with Google: the methods page offers "Continue with <server>"
    /// (OAuth) beside the Google button. Continue opens the sheet on tuwunel's authorisation endpoint with PKCE S256, a
    /// state and a scope naming a fresh device; tuwunel sends the browser to Google's page, the person continues as Ada,
    /// approves Fabric on tuwunel's approval page and continues to the app's callback; the app exchanges the code and
    /// confirms the owner with `whoami`. The window shows Ada's account on exactly the device the scope named, which
    /// tuwunel's `whoami` confirms for the token the app syncs with.
    @Test func oauthThroughTheServersGoogleSignInUsesTheDeviceItsScopeNamed() async throws {
        let google = try await StandInIdentityProvider.shared()
        let configuration = try await google.configuration(providers: [.google], password: .offered, oauth: .brokered)
        try await CapabilityScenario.run(configuration: configuration) { scenario in
            // Arrange
            let ada = StandInAccount.named("ada-\(scenario.server.tenant.naming.tag)")
            try await google.addAccount(ada, to: .google)
            let sheet = TestSheet()
            let app = try await scenario.launchApp(sheet: sheet)
            let flow = try await app.continueToMethods()
            let page = await app.drawnPage(of: flow)

            // Act
            try await app.pressOAuth(on: flow, sheet: sheet)
            let address = try sheet.openAddress()
            let callback = try await StandInBrowser().run(address, choosing: .account(ada)).callback()
            await app.act { sheet.returnCallback(callback) }
            let session = try await app.signedInSession()
            let token = try #require(try await scenario.server.tokensSeen(through: app.listener).last)
            let owner = try await Self.whoami(token, at: scenario.server.tenant.serverURL)

            // Assert
            let scope = try #require(Self.query("scope", of: address))
            let device = try #require(scope.split(separator: " ").first { $0.hasPrefix("urn:matrix:client:device:") }?.split(separator: ":").last)
            #expect(Self.methods(of: page).dropFirst() == ["Google", "Sign In with Another Device…"])
            #expect(Self.methods(of: page).first?.hasPrefix("Continue with 127.0.0.1:") == true)
            #expect(Self.hasFields(page))
            #expect(address.path() == "/_tuwunel/oidc/authorize")
            #expect(Self.query("code_challenge_method", of: address) == "S256")
            #expect(Self.query("redirect_uri", of: address) == "\(BuildIdentity.channel.bundleIdentifier):/oauth/callback")
            #expect(Self.query("state", of: callback) == Self.query("state", of: address))
            #expect(session.surface.account.deviceId.rawValue == String(device))
            #expect(owner == Owner(user: ada.userID(on: scenario.server.tenant.serverName), device: String(device)))
        }
    }

    /// Three ways an OAuth sign-in ends without a session: the person closes the sheet (methods again, no notice); the
    /// person presses Deny on tuwunel's approval page, which shows its refusal and never redirects (closing the sheet then
    /// is the same); and an authorisation server that redirects back with `error=access_denied` and the attempt's own
    /// state, which tuwunel never does but MAS does, so the test builds that callback from the attempt's real state (the
    /// weaker oracle: the app's reading of the error is checked, not a server's sending of it; `BrowserSignInAnswersCapabilityTests`
    /// has a server send it). It ends as the "declined" notice. In none of them does the app confirm a token with `whoami`,
    /// which follows every code exchange.
    @Test func closingDenyingOrARefusedCallbackEndsTheOAuthSignInWithoutASession() async throws {
        let google = try await StandInIdentityProvider.shared()
        let configuration = try await google.configuration(providers: [.google], password: .offered, oauth: .brokered)
        try await CapabilityScenario.run(configuration: configuration) { scenario in
            // Arrange
            let ada = StandInAccount.named("ada-\(scenario.server.tenant.naming.tag)")
            try await google.addAccount(ada, to: .google)
            let sheet = TestSheet()
            let app = try await scenario.launchApp(sheet: sheet)
            let flow = try await app.continueToMethods()
            let mark = try await app.listener.logMark()

            // Act
            try await app.pressOAuth(on: flow, sheet: sheet)
            await app.act { sheet.close() }
            try await app.settle("the methods page after closing") { app.methodsShown(by: flow) != nil }
            let afterClosing = app.methodsShown(by: flow)
            try await app.pressOAuth(on: flow, sheet: sheet)
            let denied = try await StandInBrowser().run(try sheet.openAddress(), choosing: .account(ada), approval: .deny)
            await app.act { sheet.close() }
            try await app.settle("the methods page after denying") { app.methodsShown(by: flow) != nil }
            let afterDenying = app.methodsShown(by: flow)
            try await app.pressOAuth(on: flow, sheet: sheet)
            let state = try #require(Self.query("state", of: try sheet.openAddress()))
            let refused = try #require(
                URL(string: "\(BuildIdentity.channel.bundleIdentifier):/oauth/callback?error=access_denied&state=\(state)"))
            await app.act { sheet.returnCallback(refused) }
            try await app.settle("the methods page after the refusal") { app.methodsShown(by: flow) != nil }
            let afterRefusal = app.methodsShown(by: flow)
            let confirmations = try await app.listener.log(since: mark).filter { $0.path == "/_matrix/client/v3/account/whoami" }

            // Assert
            guard case .page(let status, _, let body) = denied else {
                Issue.record("denying reached the app: \(denied)")
                return
            }
            #expect(status == 200)
            #expect(!body.contains("oauth/callback"))
            #expect(afterClosing == MethodsShown(notice: nil))
            #expect(afterDenying == MethodsShown(notice: nil))
            #expect(afterRefusal == MethodsShown(notice: .declined))
            #expect(confirmations.isEmpty)
            #expect(app.composition.window?.session == nil)
        }
    }

    /// A callback with another state (a stale redirect of an earlier attempt, or a made-up one) arriving in the sheet is
    /// not exchanged: the sheet opens again on the same attempt, and the person's own approval then signs in with the
    /// one code exchange it was issued for.
    @Test func anOAuthCallbackOfAnotherStateIsNotExchanged() async throws {
        let google = try await StandInIdentityProvider.shared()
        let configuration = try await google.configuration(providers: [.google], password: .offered, oauth: .brokered)
        try await CapabilityScenario.run(configuration: configuration) { scenario in
            // Arrange
            let ada = StandInAccount.named("ada-\(scenario.server.tenant.naming.tag)")
            try await google.addAccount(ada, to: .google)
            let sheet = TestSheet()
            let app = try await scenario.launchApp(sheet: sheet)
            let flow = try await app.continueToMethods()
            try await app.pressOAuth(on: flow, sheet: sheet)
            let address = try sheet.openAddress()
            let forged = try #require(
                URL(string: "\(BuildIdentity.channel.bundleIdentifier):/oauth/callback?code=made-up-code&state=another-attempts-state"))
            let mark = try await app.listener.logMark()

            // Act
            await app.act { sheet.returnCallback(forged) }
            try await app.settle("the sheet open again") { sheet.isOpen && sheet.opened.count == 2 }
            let reopened = try sheet.openAddress()
            let confirmationsAfterForged = try await app.listener.log(since: mark).filter { $0.path == "/_matrix/client/v3/account/whoami" }.count
            let callback = try await StandInBrowser().run(reopened, choosing: .account(ada)).callback()
            await app.act { sheet.returnCallback(callback) }
            let session = try await app.signedInSession()

            // Assert
            #expect(reopened == address)
            #expect(confirmationsAfterForged == 0)
            #expect(session.surface.account.userId == (try ada.matrixUser(on: scenario.server.tenant.serverName)))
        }
    }

    /// After an OAuth sign-in the server expires the access token the app syncs with (as a server whose access tokens are
    /// short-lived does: `M_UNKNOWN_TOKEN` with `soft_logout`). The app refreshes at tuwunel's token endpoint with the
    /// session's refresh token and goes on with the new token: its next syncs carry a token tuwunel says belongs to the
    /// same user and the same device, Bob's invitation sent after the expiry appears, and the window still shows the
    /// session it had, never the sign-in.
    @Test func anOAuthSessionSurvivesTheServerExpiringItsAccessToken() async throws {
        let google = try await StandInIdentityProvider.shared()
        let configuration = try await google.configuration(providers: [.google], password: .offered, oauth: .brokered)
        try await CapabilityScenario.run(configuration: configuration) { scenario in
            // Arrange
            let ada = StandInAccount.named("ada-\(scenario.server.tenant.naming.tag)")
            try await google.addAccount(ada, to: .google)
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let sheet = TestSheet()
            let app = try await scenario.launchApp(sheet: sheet)
            let flow = try await app.continueToMethods()
            try await app.pressOAuth(on: flow, sheet: sheet)
            let callback = try await StandInBrowser().run(try sheet.openAddress(), choosing: .account(ada)).callback()
            await app.act { sheet.returnCallback(callback) }
            let session = try await app.signedInSession()
            let key = session.surface.account.key
            let user = try ada.matrixUser(on: scenario.server.tenant.serverName)
            let expired = try #require(try await scenario.server.tokensSeen(through: app.listener).last)
            let mark = try await app.listener.logMark()

            // Act
            try await app.listener.expireAccessToken(expired, logout: .soft)
            let first = try await scenario.server.createRoom(as: bob.account, CapabilityRoomSetup(name: "Wakes the sync", invite: [user]))
            let listener = app.listener
            try await app.settle("a request with a new token", untilAsync: {
                let log = (try? await listener.log(since: mark)) ?? []
                return log.contains { $0.accessToken != nil && $0.accessToken != expired }
            })
            let second = try await scenario.server.createRoom(as: bob.account, CapabilityRoomSetup(name: "After the refresh", invite: [user]))
            try await app.settle("Bob's invitations") {
                [first, second].allSatisfy { room in session.listModel.content.items.contains { $0.id == room } }
            }
            let after = try await app.listener.log(since: mark)
            let refusedAt = try #require(after.firstIndex { $0.accessToken == expired && $0.status == 401 })
            let renewed = try #require(after.last(where: { $0.accessToken != nil && $0.accessToken != expired && $0.status == 200 })?.accessToken)
            let owner = try await Self.whoami(renewed, at: scenario.server.tenant.serverURL)

            // Assert
            #expect(after[refusedAt...].contains { $0.accessToken == renewed && $0.status == 200 })
            #expect(!after[after.index(after: refusedAt)...].contains { $0.accessToken == expired && $0.status == 200 })
            #expect(owner == Owner(user: user.rawValue, device: session.surface.account.deviceId.rawValue))
            #expect(app.composition.window?.session?.surface.account.key == key)
            #expect(app.composition.signIn == nil)
        }
    }

    // MARK: Reading

    /// `POST /login`'s path.
    private static let loginPath = "/_matrix/client/v3/login"

    /// The titles of the page's method buttons, in order.
    private static func methods(of page: SetupPage) -> [String] {
        page.parts.compactMap { part in
            if case .method(let method) = part { method.title } else { nil }
        }
    }

    /// Whether the page draws a text field (the account or password field).
    private static func hasFields(_ page: SetupPage) -> Bool {
        page.parts.contains { part in
            if case .field = part { true } else { false }
        }
    }

    /// The query item `name` of `url`.
    private static func query(_ name: String, of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }

    /// The `attempt` query item of a `redirectUrl` or a callback.
    private static func attempt(in address: String) -> String? {
        URLComponents(string: address)?.queryItems?.first { $0.name == "attempt" }?.value
    }

    /// Who `token` belongs to, asked of tuwunel directly.
    private static func whoami(_ token: String, at server: URL) async throws -> Owner {
        let root = try await HarnessHTTP(baseURL: server).send(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), bearer: token
        ).requiring(status: 200..<300, path: "whoami").document().root
        return Owner(user: try root.decode(String.self, at: "user_id"), device: try root.decode(String.self, at: "device_id"))
    }
}

/// A user and device as `whoami` names them.
private struct Owner: Equatable {
    /// The user ID.
    let user: String
    /// The device ID.
    let device: String
}
