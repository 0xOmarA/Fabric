import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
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
@Suite(.serialized, .scratchDirectory)
struct SignInCompositionTests {
    /// A Mac with no account launches to the sign-in page over the window's whole content with the toolbar hidden, as
    /// Slack shows its sign-in page, and the rail and split view under it hidden, so neither VoiceOver nor the key-view
    /// loop reaches what the page covers; a password sign-in creates the account,
    /// whose store custody finds usable and whose creation transaction seeded the bootstrap checklist, and the window
    /// shows its room list, its rail and its toolbar in place of the page, and its card the first-conversation actions
    /// (C-11: the card stayed blank once the first run handed the window over).
    /// A new account's server: no key backup and no published keys, so first run can read the account's security.
    @Test func passwordSignInOnAnEmptyMacCreatesTheAccountAndShowsIt() async throws {
        // Arrange
        let scene = try AppScene()
        Self.scriptHomeserver(on: scene.transport, flows: #"[{"type":"m.login.password"}]"#)
        scene.transport.hold(.get, "/_matrix/client/v3/sync")
        scene.transport.answer(.get, "/_matrix/client/v3/room_keys/version", status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"No backup"}"#)
        scene.transport.answer(
            .post, "/_matrix/client/v3/keys/query", status: 200, body: #"{"device_keys":{},"master_keys":{},"self_signing_keys":{},"user_signing_keys":{}}"#)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)
        let formShown = composition.window?.signInPage === signIn.controller
        let shell = try #require(composition.window?.shell.view)
        let pageOver = (inShell: shell.subviews.contains { $0 === signIn.controller.view }, frame: signIn.controller.view.frame, last: shell.subviews.last)
        let toolbarOverPage = composition.window?.toolbar.state
        let window = try #require(composition.window)
        let covered = [window.shell.rail, window.split.view]
        let coveredHidden = covered.map(\.isHiddenOrHasHiddenAncestor)
        let reachable = Self.accessibleViews(under: shell).filter { view in covered.contains { view.isDescendant(of: $0) } }.map { "\(type(of: $0))" }

        // Act
        signIn.model.submitServer(Self.server)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        let methods = signIn.model.state
        signIn.model.signIn(user: "me", password: "secret")
        await scene.settle { composition.window?.session != nil || Self.hasStopped(signIn.model.state) }
        let shown = try #require(composition.window?.session?.surface.account)
        let firstRun = try #require(window.firstRun)
        let stillCovered = (window.signInPage === signIn.controller, covered.map(\.isHiddenOrHasHiddenAncestor))
        let keepsProgress = signIn.controller.form?.view as? SetupPageView
        let releasedCredentialEditor = !(signIn.controller.form is SetupFlowController)
        scene.transport.answerOnce(.get, "/_matrix/client/v3/sync", status: 200, body: #"{"next_batch":"first"}"#)
        await scene.settle { firstRun.controller != nil }
        let hasOnboarding = firstRun.controller != nil
        firstRun.finished()
        await scene.settled {}
        let card = window.pane.tabContent?.view as? TextStateView
        let status: String? = if case .status(let words) = window.pane.content { words } else { nil }
        let cardShown = (card.map { !$0.isHiddenOrHasHiddenAncestor } ?? false) || status == AppCopy.noRoomSelected
        let pageAfterSignIn = window.signInPage
        let toolbarAfterSignIn = composition.window?.toolbar.state
        let shownAfterSignIn = covered.map(\.isHiddenOrHasHiddenAncestor)
        let verdict = await StoreCustody(
            custodian: scene.custodian, host: FixedHost(), bindings: StoreBindingReader(profile: .host), root: scene.paths
        ).check(shown.key, deadline: .background)
        let checklist = try await scene.read(shown.key) { snapshot throws(StoreFailure) in try DeviceBootstrap.rows(in: snapshot).count }
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(formShown)
        #expect(pageOver.inShell && pageOver.last === signIn.controller.view, "the page is not over the window's content")
        #expect(pageOver.frame == shell.bounds, "the page covers \(pageOver.frame) of \(shell.bounds)")
        #expect(toolbarOverPage.map { if case .hidden = $0 { true } else { false } } == true, "the toolbar shows over the sign-in page")
        #expect(coveredHidden == [true, true], "the rail and split view under the page are shown: \(coveredHidden)")
        #expect(reachable.isEmpty, "VoiceOver reaches \(reachable) under the sign-in page")
        #expect(stillCovered.0 && stillCovered.1 == [true, true], "the empty account escaped the sign-in cover")
        #expect(keepsProgress?.page.title == SetupCopy.settingUp && releasedCredentialEditor)
        #expect(hasOnboarding)
        #expect(shownAfterSignIn == [false, false], "the rail and split view stayed hidden after sign-in: \(shownAfterSignIn)")
        #expect(pageAfterSignIn == nil, "the sign-in page stayed over the account's window")
        #expect(cardShown, "C-11: the card stayed blank after the first run: \(String(describing: card)), status \(String(describing: status))")
        #expect(toolbarAfterSignIn.map { if case .hidden = $0 { false } else { true } } == true, "the toolbar stayed hidden")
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

    /// Single sign-on opens the browser sheet; its callback, which names the attempt the sheet's `redirectUrl`
    /// carries, reaches the app as an opened URL, which the composition hands to the waiting session instead of the
    /// activation queue, and the sign-in completes with the callback's login token. A URL that is not the callback
    /// passes on to the queue.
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
        await scene.settle { !scene.browser.requests.isEmpty || Self.hasStopped(signIn.model.state) }
        let redirect = try #require(scene.browser.requests.first.flatMap { Self.query("redirectUrl", of: $0.url) })
        let callback = "\(redirect)&loginToken=token-from-the-browser"
        let other = "x-fabric-open://n?v=1&k=lastState"

        // Act
        let passedOn = composition.takeSignInCallbacks([other, callback])
        await scene.settle { composition.window?.session != nil || scene.browser.requests.count > 1 }
        let shown = composition.window?.session?.surface.account
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(redirect.hasPrefix("\(BuildIdentity.channel.bundleIdentifier):/sso/callback?attempt="))
        #expect(passedOn == [other])
        #expect(shown?.deviceId == (try DeviceId("NEWDEVICE")))
        #expect(scene.browser.requests.count == 1)
        #expect(scene.transport.count(.post, "/_matrix/client/v3/login") == 1)
        #expect(end == .quit)
    }

    /// While a single sign-on waits, URLs of Fabric's callback that another process or page opens with a made-up
    /// token (without the attempt's identifier, with another identifier) are not the waiting attempt's: the sign-in
    /// does not take them (they pass on to the activation queue, which opens nothing for them), the sheet the user signs
    /// in with stays open, nothing reaches `POST /login` and no account exists; closing the sheet returns to the methods.
    @Test func unsolicitedSingleSignOnCallbackDoesNotSignIn() async throws {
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
        await scene.settle { !scene.browser.requests.isEmpty || Self.hasStopped(signIn.model.state) }
        let scheme = BuildIdentity.channel.bundleIdentifier
        let unsolicited = [
            "\(scheme):/sso/callback?loginToken=made-up-token",
            "\(scheme):/sso/callback?attempt=someone-elses-attempt&loginToken=made-up-token",
        ]

        // Act
        let passedOn = composition.takeSignInCallbacks(unsolicited)
        let rested = await scene.rest()
        let waiting = signIn.model.state
        scene.browser.end(.closedByUser)
        await scene.settle { !Self.isWorking(signIn.model.state) }
        let ended = signIn.model.state
        let session = composition.window?.session
        let accounts = try await composition.process?.registry.accounts().count
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(rested == .resting)
        #expect(passedOn == unsolicited)
        #expect(scene.browser.requests.count == 1)
        #expect(scene.browser.cancellations == 0)
        #expect(scene.transport.count(.post, "/_matrix/client/v3/login") == 0)
        #expect(session == nil)
        #expect(accounts == 0)
        #expect(Self.isWorking(waiting), "\(waiting)")
        #expect(Self.isChoosing(ended), "\(ended)")
        #expect(end == .quit)
    }

    /// Creating an account on a legacy server whose registration probe finds registration open swaps the sign-in pages
    /// for the Create Account page, whose footer leads with Back (the container shows no Back of its own); Back returns
    /// to the server's sign-in methods and the sign-in pages.
    @Test func registrationFormReplacesTheSignInFormAndBackReturnsToIt() async throws {
        // Arrange
        let scene = try AppScene()
        Self.scriptHomeserver(on: scene.transport, flows: #"[{"type":"m.login.password"}]"#)
        scene.transport.answer(.post, "/_matrix/client/v3/register", status: 401, body: #"{"session":"probe","flows":[{"stages":["m.login.dummy"]}],"params":{}}"#)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let signIn = try #require(composition.signIn)
        let signInForm = signIn.controller.form
        signIn.model.submitServer(Self.server)
        await scene.settle { Self.offersRegistration(signIn.model.state) }

        // Act
        signIn.model.requestRegistration()
        await scene.settle { signIn.registration != nil || !Self.asksForRegistration(signIn.model.state) }
        let registrationForm = signIn.controller.form
        let page = try #require(registrationForm as? SetupRegistrationController)
        let backShown = page.pageView.page.footer.leading?.action == .back
        page.perform(.back)
        await scene.settle { signIn.registration == nil }
        let returned = signIn.model.state
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(registrationForm !== signInForm)
        #expect(backShown)
        #expect(Self.isChoosing(returned), "\(returned)")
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
        scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: Self.oauthVersions)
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

    /// Answers discovery with matrix.org's own answers (`MatrixOrgAnswers`), the status check of the identity server its
    /// well-known file declares as vector.im answers it, and dynamic client registration at its authorisation server; any
    /// other request fails as not connected.
    static func scriptMatrixOrg(on transport: CountingTransport) {
        transport.answer(.get, "/.well-known/matrix/client", status: 200, body: MatrixOrgAnswers.wellKnown)
        transport.answer(.get, "/_matrix/identity/v2", status: 200, body: MatrixOrgAnswers.identityStatus)
        transport.answer(.get, "/_matrix/client/versions", status: 200, body: MatrixOrgAnswers.versions)
        transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 200, body: MatrixOrgAnswers.authMetadata)
        transport.answer(.get, "/_matrix/client/v3/login", status: 200, body: MatrixOrgAnswers.loginFlows)
        transport.answer(.post, "/oauth2/registration", status: 201, body: #"{"client_id":"fabric-client"}"#)
    }

    /// The views behind the accessibility elements VoiceOver reaches under `view`, depth first: each element's view, or
    /// the view a cell names as its parent, and its own children in turn; a hidden view and everything in it are not
    /// among them.
    static func accessibleViews(under view: NSView) -> [NSView] {
        var found: [NSView] = []
        var pending: [Any] = view.accessibilityChildren() ?? []
        var visited = 0
        while let element = pending.popLast(), visited < 20_000 {
            visited += 1
            let shown = (element as? NSView) ?? ((element as? NSCell)?.accessibilityParent() as? NSView)
            if let shown, !found.contains(where: { $0 === shown }) {
                found.append(shown)
            }
            let children = (element as? NSView)?.accessibilityChildren() ?? (element as? NSCell)?.accessibilityChildren()
                ?? (element as? NSAccessibilityElement)?.accessibilityChildren()
            pending += children ?? []
        }
        return found
    }

    /// The query value `name` of `url`.
    static func query(_ name: String, of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }

    /// Whether the form runs a sign-in.
    static func isWorking(_ state: SignInState) -> Bool {
        if case .working = state {
            return true
        }
        return false
    }

    /// The password fields can appear before the registration probe answers. Wait for
    /// the same Create Account offer that a person needs before pressing the button.
    static func offersRegistration(_ state: SignInState) -> Bool {
        guard case .choosing(let options, _) = state else { return false }
        return options.registration.offer != nil
    }

    /// Whether the form asked for the registration form, which the sign-in surface brings up at its next frame; any
    /// other state means it never will.
    static func asksForRegistration(_ state: SignInState) -> Bool {
        if case .registrationRequested = state {
            return true
        }
        return false
    }

    /// Whether the form offers the server's methods.
    static func isChoosing(_ state: SignInState) -> Bool {
        if case .choosing = state {
            return true
        }
        return false
    }

    /// The metadata of an authorisation server at the scripted homeserver, with dynamic registration.
    /// The `/versions` answer of a server that serves the OAuth 2.0 API's `GET /auth_metadata`: that API and its
    /// `urn:matrix:client:` scope tokens are part of the specification from v1.15, so such a server advertises v1.15
    /// (a server that advertises only older versions is asked MSC2967's scope names, `MatrixScopeNames`).
    static let oauthVersions = #"{"versions":["v1.11","v1.12","v1.13","v1.14","v1.15"]}"#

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
