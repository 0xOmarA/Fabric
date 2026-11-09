import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import SwiftUI
import Testing

/// Change Password's Current Password in the composed app (DESIGN 3.24.2): the sheet Settings › Account Information
/// opens asks for the current password only of an account that has one Fabric knows of. The way the account signed in is
/// carried from the sign-in through the account's creation into its registry row and from there to the sheet; a guest
/// that registers a password while its window stays open is asked for it from then on.
///
/// Weaker oracle for the server: the wire answers discovery, `POST /login` and the OAuth endpoints as a homeserver and
/// its authorisation server would (the scene has no network). What these tests check is the app role's part: the
/// production sign-in, creation, registry and Settings models, and the sheet drawn over the form Settings built.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ChangePasswordCompositionTests {
    /// A password sign-in records the password and the sheet asks for it; single sign-on and OAuth leave the account with
    /// no password Fabric knows of, so the sheet draws New and Verify alone.
    @Test(arguments: SignInRoute.allCases)
    func changePasswordAsksForTheCurrentPasswordOnlyAfterAPasswordSignIn(_ route: SignInRoute) async throws {
        // Arrange
        let scene = try AppScene()
        Self.script(route, on: scene.transport)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)
        signIn.model.submitServer(SignInCompositionTests.server)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }

        // Act
        try await Self.signIn(route, model: signIn.model, composition: composition, scene: scene)
        await scene.settle { composition.window?.session != nil || SignInCompositionTests.hasStopped(signIn.model.state) }
        let window = try #require(composition.window)
        let key = try #require(window.session?.surface.key, "\(signIn.model.state)")
        let row = try await composition.process?.registry.account(key)
        window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(window.settings?.panes)
        _ = panes.view(for: .account(key, tab: .accountInformation))
        let form = try #require(panes.accountModels(key)?.form)
        let fields = Self.secureFields(of: form)
        let end = await scene.quit(composition, run: run)

        // Assert
        guard case .found(let stored)? = row else {
            Issue.record("the account has no registry row")
            return
        }
        #expect(stored.signIn == route.recorded)
        #expect(form.facts.asksCurrentPassword == (route == .password))
        #expect(fields == route.fields, "\(fields)")
        #expect(end == .quit)
    }

    /// A guest's upgrade registers a password and records it in the registry row with the access (EI 1.36 step 5): the
    /// open window's Change Password, which drew New and Verify alone for the guest, asks for the current password at
    /// once, without a relaunch, though the account's surface still holds the row it opened with.
    @Test func aGuestsUpgradeMakesChangePasswordAskForTheCurrentPassword() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: .guest)
        open.scene.transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#)
        let key = open.account.key
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.view(for: .account(key, tab: .accountInformation))
        let models = try #require(panes.accountModels(key))
        _ = await open.scene.rest()
        let asGuest = (asks: models.form.facts.asksCurrentPassword, fields: Self.secureFields(of: models.form))
        let registry = try #require(open.composition.process?.registry)
        guard case .found(let row) = try await registry.account(key) else {
            Issue.record("the guest has no row")
            await open.close()
            return
        }

        // Act
        _ = try await registry.transitionAccess(key, from: row.sequence, to: .member)
        await open.scene.settle { !models.privacy.facts.account.isGuest && models.form.facts.contacts != .loading }
        let upgraded = (asks: models.form.facts.asksCurrentPassword, fields: Self.secureFields(of: models.form))
        let opened = open.session.surface.account.signIn
        await open.close()

        // Assert
        #expect(row.signIn == .withoutPassword)
        #expect(opened == .withoutPassword)
        #expect(asGuest.asks == false)
        #expect(asGuest.fields == [.newPassword, .newPassword], "\(asGuest.fields)")
        #expect(upgraded.asks)
        #expect(upgraded.fields == [.password, .newPassword, .newPassword], "\(upgraded.fields)")
    }

    /// How a test signs in.
    enum SignInRoute: CaseIterable, CustomTestStringConvertible {
        /// A password at the server's `m.login.password`.
        case password
        /// The server's single sign-on, whose browser callback carries a login token.
        case singleSignOn
        /// The authorisation server's code grant.
        case oauth

        /// The name the test runner shows.
        var testDescription: String {
            switch self {
            case .password: "password"
            case .singleSignOn: "single sign-on"
            case .oauth: "OAuth"
            }
        }

        /// What the registry row records.
        var recorded: SignInMethod {
            self == .password ? .password : .withoutPassword
        }

        /// The sheet's secure fields, top to bottom: Current Password only after a password sign-in.
        var fields: [NSTextContentType?] {
            self == .password ? [.password, .newPassword, .newPassword] : [.newPassword, .newPassword]
        }
    }

    /// Answers discovery for `route`: the server's legacy flows, and for OAuth the authorisation server's metadata, its
    /// client registration and its token exchange.
    static func script(_ route: SignInRoute, on transport: CountingTransport) {
        switch route {
        case .password:
            SignInCompositionTests.scriptHomeserver(on: transport, flows: #"[{"type":"m.login.password"}]"#)
        case .singleSignOn:
            SignInCompositionTests.scriptHomeserver(on: transport, flows: #"[{"type":"m.login.sso"}]"#)
        case .oauth:
            SignInCompositionTests.scriptHomeserver(on: transport, flows: #"[{"type":"m.login.password"}]"#)
            transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 200, body: SignInCompositionTests.oauthMetadata)
            transport.answer(.post, "/oauth/register", status: 201, body: #"{"client_id":"fabric-client"}"#)
            transport.answer(.post, "/oauth/token", status: 200, body: #"{"access_token":"oauth-token","token_type":"Bearer"}"#)
        }
    }

    /// Signs in through the form's `route`: the password, or the browser sheet answered with the callback the server's
    /// page would send (a login token, or the authorisation code with the attempt's `state`, after which the server's
    /// `whoami` names the device the attempt asked for).
    static func signIn(_ route: SignInRoute, model: SignInModel, composition: AppComposition, scene: AppScene) async throws {
        switch route {
        case .password:
            model.signIn(user: "me", password: "secret")
        case .singleSignOn:
            guard case .choosing(let options, _) = model.state, let choice = options.singleSignOn.first else {
                throw ChangePasswordSceneError.methodNotOffered("\(model.state)")
            }
            model.signIn(singleSignOn: choice)
            await scene.settle { !scene.browser.requests.isEmpty || SignInCompositionTests.hasStopped(model.state) }
            let redirect = try #require(scene.browser.requests.first.flatMap { SignInCompositionTests.query("redirectUrl", of: $0.url) })
            _ = composition.takeSignInCallbacks(["\(redirect)&loginToken=token-from-the-browser"])
        case .oauth:
            model.signInWithOAuth(.signIn)
            await scene.settle { !scene.browser.requests.isEmpty || SignInCompositionTests.hasStopped(model.state) }
            let request = try #require(scene.browser.requests.first, "\(model.state)")
            let state = try #require(SignInCompositionTests.query("state", of: request.url))
            let scope = try #require(SignInCompositionTests.query("scope", of: request.url))
            let prefix = "urn:matrix:client:device:"
            let device = try #require(scope.split(separator: " ").first { $0.hasPrefix(prefix) }?.dropFirst(prefix.count))
            scene.transport.answer(
                .get, "/_matrix/client/v3/account/whoami", status: 200, body: #"{"user_id":"@me:fabric.test","device_id":"\#(device)"}"#)
            let callback = try #require(URL(string: "\(BuildIdentity.channel.bundleIdentifier):/oauth/callback?state=\(state)&code=oauth-code"))
            scene.browser.end(.callback(callback))
        }
    }

    /// The content types of the secure fields of the Change Password sheet over `form`, top to bottom.
    static func secureFields(of form: AccountFormModel) -> [NSTextContentType?] {
        let host = NSHostingView(rootView: ChangePasswordSheet(model: form))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let fields = descendants(of: host).compactMap { $0 as? NSSecureTextField }.sorted { top(of: $0, in: host) < top(of: $1, in: host) }
        let types = fields.map(\.contentType)
        window.close()
        return types
    }

    /// How far `view`'s top is from `root`'s top.
    static func top(of view: NSView, in root: NSView) -> CGFloat {
        let frame = root.convert(view.bounds, from: view)
        return root.isFlipped ? frame.minY : root.bounds.height - frame.maxY
    }

    /// Every view under `root`, depth first.
    static func descendants(of root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}

/// Why the scene could not drive a sign-in.
private enum ChangePasswordSceneError: Error {
    /// The server's methods did not offer the route; the form was in this state.
    case methodNotOffered(String)
}
