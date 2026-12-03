import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSQLite
import FabricStore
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
    /// A rebound Cancel reaches the password form with the editing state still intact.
    @Test func cancelPasswordShortcutClosesTheHostedForm() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let pane: SettingsPane = .account(open.account.key, tab: .accountInformation)
        open.window.openSettings(pane)
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: pane)
        let form = try #require(panes.accountModels(open.account.key)?.form)
        let command = try #require(ShortcutRegistry.commands.first { $0.id == "settings.sheet.password.cancel" })
        let bindings = ShortcutBindings.shared
        let original = bindings.keys(for: command)
        defer { bindings.set(original, for: command) }
        form.showPasswordSheet(.editing(newPassword: nil, other: nil))
        let host = NSHostingView(rootView: ChangePasswordSheet(model: form))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 600),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let changed = MenuKeyEquivalent("p", [.command, .control, .option, .shift])
        let event = try #require(MenuReachabilityTests.keyDown(changed, in: window))

        // Act
        let assigned = bindings.set([changed], for: command)
        let ran = window.takeHostedFormShortcut(event)
        let closed = form.passwordSheet == nil
        form.showPasswordSheet(.editing(newPassword: nil, other: nil))
        bindings.set([], for: command)
        let cleared = window.takeHostedFormShortcut(event)
        let stayed = form.passwordSheet != nil
        bindings.set(command.defaultKeys, for: command)
        let reset = window.takeHostedFormShortcut(event)
        form.showPasswordSheet(nil)
        window.close()
        await open.close()

        // Assert
        #expect(assigned == .available)
        #expect(ran && closed)
        #expect(!cleared && stayed)
        #expect(!reset && !bindings.hasOverride(for: command))
    }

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
        window.firstRun?.finished()
        window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(window.settings?.panes)
        _ = panes.content(for: .account(key, tab: .accountInformation))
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

    /// A guest's upgrade on its own device, run by the app's runtime from the server's whoami to the access change (EI
    /// 1.36 steps 1 to 5), registers a password and records it in the registry row with the access: the open window's
    /// Change Password, which drew New and Verify alone for the guest, asks for the current password at once, without a
    /// relaunch, though the account's surface still holds the row it opened with. The test waits for the form itself to
    /// draw the member: Privacy & Security is redrawn by other work too (the blocked people's read), so it can show the
    /// member before the form's own redraw has run.
    @Test func aGuestsUpgradeMakesChangePasswordAskForTheCurrentPassword() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: .guest)
        let key = open.account.key
        Self.scriptGuestUpgrade(on: open.scene.transport, account: open.account, answeredDevice: open.account.deviceId.rawValue)
        ReauthenticationCompositionTests.answerOwnKeysQuery(
            on: open.scene.transport, account: open.account, keys: try await ReauthenticationCompositionTests.identityKeys(of: open))
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: .account(key, tab: .accountInformation))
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
        let outcome = await Self.upgrade(key, in: open)
        await open.scene.settle {
            models.form.facts.account.access == .member && !models.privacy.facts.account.isGuest && models.form.facts.contacts != .loading
        }
        let upgraded = (asks: models.form.facts.asksCurrentPassword, fields: Self.secureFields(of: models.form))
        let opened = open.session.surface.account.signIn
        let after = try await registry.account(key)
        let registrations = open.scene.transport.requests(.post, "/_matrix/client/v3/register").count
        await open.close()

        // Assert
        #expect(outcome == .upgraded)
        #expect(registrations == 1)
        #expect(row.signIn == .withoutPassword)
        #expect(opened == .withoutPassword)
        guard case .found(let member) = after else {
            Issue.record("the upgraded account has no row")
            return
        }
        #expect(member.access == .member)
        #expect(member.signIn == .password)
        #expect(asGuest.asks == false)
        #expect(asGuest.fields == [.newPassword, .newPassword], "\(asGuest.fields)")
        #expect(upgraded.asks)
        #expect(upgraded.fields == [.password, .newPassword, .newPassword], "\(upgraded.fields)")
    }

    /// A guest's upgrade that the server answers on another device (EI 1.36 step 3) creates that device's account in
    /// the guest's place: the app's runtime records the password the upgrade registered on the new row
    /// (`SignInFlows.upgradeGuest`'s session), the guest retires, the window shows the new account, and its Change
    /// Password asks for the current password.
    @Test func aGuestsUpgradeOnAnotherDeviceSignsInTheNewAccountWithItsPassword() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: .guest)
        let guest = open.account.key
        Self.scriptGuestUpgrade(on: open.scene.transport, account: open.account, answeredDevice: "UPGRADEDDEV")
        _ = await open.scene.rest()
        let registry = try #require(open.composition.process?.registry)

        // Act
        let outcome = await Self.upgrade(guest, in: open)
        await open.scene.settle(untilAsync: {
            let rows = (try? await registry.accounts()) ?? []
            return rows.contains { $0.replaces == .replacing(guest) && $0.stage == .active }
        })
        await open.scene.settle { open.window.session.map { $0.surface.key != guest } ?? false }
        let rows = try await registry.accounts()
        let window = open.window
        let shown = window.session?.surface.key
        guard let member = rows.first(where: { $0.replaces == .replacing(guest) }) else {
            Issue.record("no account replaced the guest: \(rows)")
            await open.close()
            return
        }
        window.openSettings(.account(member.key, tab: .accountInformation))
        guard let panes = window.settings?.panes else {
            Issue.record("Settings did not open")
            await open.close()
            return
        }
        _ = panes.content(for: .account(member.key, tab: .accountInformation))
        guard let models = panes.accountModels(member.key) else {
            Issue.record("the new account has no Settings models")
            await open.close()
            return
        }
        _ = await open.scene.rest()
        let asks = models.form.facts.asksCurrentPassword
        let fields = Self.secureFields(of: models.form)
        await open.close()

        // Assert
        guard case .upgradedOnNewDevice(let session) = outcome else {
            Issue.record("the upgrade ended \(outcome)")
            return
        }
        #expect(session.deviceId == (try DeviceId("UPGRADEDDEV")))
        #expect(member.deviceId == (try DeviceId("UPGRADEDDEV")))
        #expect(member.access == .member)
        #expect(member.signIn == .password)
        #expect(rows.first { $0.key == guest }?.stage == .retired(.replacedAtUpgrade))
        #expect(shown == member.key)
        #expect(asks)
        #expect(fields == [.password, .newPassword, .newPassword], "\(fields)")
    }

    /// A re-authentication on the account's own row signs in again, perhaps another way than its first sign-in (EI
    /// 1.11): an account that signed in with a password and signs in again through OAuth after a soft logout has no
    /// password Fabric knows of from then on. The re-authentication records the method on the row with the stage, and
    /// the open window's Change Password draws New and Verify alone.
    @Test func aReauthenticationByAnotherWayChangesWhatChangePasswordAsksFor() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let key = open.account.key
        ReauthenticationCompositionTests.scriptAuthorisationServer(
            on: open.scene.transport, account: open.account, keys: try await ReauthenticationCompositionTests.identityKeys(of: open))
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: .account(key, tab: .accountInformation))
        let models = try #require(panes.accountModels(key))
        _ = await open.scene.rest()
        let before = (asks: models.form.facts.asksCurrentPassword, fields: Self.secureFields(of: models.form))

        // Act
        let end = try await ReauthenticationCompositionTests.reauthenticate(open, registering: "client-1")
        await open.scene.settle { !models.form.facts.asksCurrentPassword }
        let after = (asks: models.form.facts.asksCurrentPassword, fields: Self.secureFields(of: models.form))
        let row = try await open.composition.process?.registry.account(key)
        await open.close()

        // Assert
        #expect(before.asks)
        #expect(before.fields == [.password, .newPassword, .newPassword], "\(before.fields)")
        #expect(end == .resumed)
        guard case .found(let stored)? = row else {
            Issue.record("the account has no registry row")
            return
        }
        #expect(stored.stage == .active)
        #expect(stored.signIn == .withoutPassword)
        #expect(after.asks == false)
        #expect(after.fields == [.newPassword, .newPassword], "\(after.fields)")
    }

    /// A registry row from before Fabric recorded the sign-in method learns it when Settings opens: a server whose sign-in
    /// methods offer no password leaves the account without one, so the row records it and the open form's Change Password
    /// draws New and Verify alone once the server answered; a server that offers a password beside single sign-on tells
    /// nothing, so the row stays not recorded and Change Password keeps asking for the current password. The form is
    /// drawn before the server answers, so the learnt method redraws it.
    @Test(arguments: ServerSignInMethods.allCases)
    func aRowFromBeforeTheMethodWasRecordedLearnsItFromTheServersSignInMethods(_ methods: ServerSignInMethods) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try Self.forgetSignInMethod(of: account.key, in: scene.paths)
        }
        let key = open.account.key
        let opened = open.session.signIn
        open.scene.transport.answer(.get, "/_matrix/client/v3/login", status: 200, body: #"{"flows":\#(methods.flows)}"#)
        let settings = open.session.settings
        let registry = try #require(open.composition.process?.registry)

        // Act
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: .account(key, tab: .accountInformation))
        let models = try #require(panes.accountModels(key))
        let before = (asks: models.form.facts.asksCurrentPassword, fields: Self.secureFields(of: models.form))
        await open.scene.settle(untilAsync: {
            guard case .found(let row) = try? await registry.account(key) else {
                return false
            }
            return row.signIn == methods.recorded && open.session.signIn == methods.recorded
        })
        _ = await open.scene.rest()
        let row = try await registry.account(key)
        let fields = Self.secureFields(of: models.form)
        let asks = models.form.facts.asksCurrentPassword
        let reads = settings.statistics.signInReads
        await open.close()

        // Assert
        #expect(opened == .notRecorded)
        #expect(before.asks)
        #expect(before.fields == [.password, .newPassword, .newPassword], "\(before.fields)")
        guard case .found(let stored) = row else {
            Issue.record("the account has no registry row")
            return
        }
        #expect(stored.signIn == methods.recorded)
        #expect(asks == methods.asks)
        #expect(fields == methods.fields, "\(fields)")
        #expect(reads == 1)
    }

    /// What a server offers at `GET /login`, for a row that records no sign-in method.
    enum ServerSignInMethods: CaseIterable, CustomTestStringConvertible {
        /// Single sign-on alone.
        case singleSignOnOnly
        /// A password beside single sign-on.
        case passwordAndSingleSignOn

        /// The name the test runner shows.
        var testDescription: String {
            switch self {
            case .singleSignOnOnly: "single sign-on only"
            case .passwordAndSingleSignOn: "password and single sign-on"
            }
        }

        /// The flows the server lists.
        var flows: String {
            switch self {
            case .singleSignOnOnly: #"[{"type":"m.login.sso"},{"type":"m.login.token"}]"#
            case .passwordAndSingleSignOn: #"[{"type":"m.login.password"},{"type":"m.login.sso"},{"type":"m.login.token"}]"#
            }
        }

        /// What the row records once Settings read them.
        var recorded: SignInMethod {
            self == .singleSignOnOnly ? .withoutPassword : .notRecorded
        }

        /// Whether Change Password asks for the current password.
        var asks: Bool {
            self == .passwordAndSingleSignOn
        }

        /// The sheet's secure fields, top to bottom.
        var fields: [NSTextContentType?] {
            asks ? [.password, .newPassword, .newPassword] : [.newPassword, .newPassword]
        }
    }

    /// Turns the registry row of `account` under `paths` into one written before Fabric recorded the sign-in method
    /// (`sign_in` 1, the column's default after the version 3 migration).
    static func forgetSignInMethod(of account: AccountKey, in paths: FabricPaths) throws {
        let connection = try SQLiteConnection(path: paths.registry.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        try connection.execute("UPDATE account SET sign_in = 1 WHERE account_key = '\(account.rawValue)'")
    }

    /// Answers a guest upgrade of `account` as a server that upgrades guests does: `whoami` with the guest token says
    /// `is_guest` once and a full account from then on (the answered token's check), `GET /login` lists the password
    /// flow, and `POST /register` answers the guest's user on `answeredDevice` with a member token.
    static func scriptGuestUpgrade(on transport: CountingTransport, account: RegisteredAccount, answeredDevice: String) {
        let user = account.userId.rawValue
        let device = account.deviceId.rawValue
        transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#)
        transport.answer(.get, "/_matrix/client/v3/login", status: 200, body: #"{"flows":[{"type":"m.login.password"}]}"#)
        transport.answerOnce(.get, "/_matrix/client/v3/account/whoami", status: 200, body: #"{"user_id":"\#(user)","device_id":"\#(device)","is_guest":true}"#)
        transport.answer(.get, "/_matrix/client/v3/account/whoami", status: 200, body: #"{"user_id":"\#(user)","device_id":"\#(answeredDevice)","is_guest":false}"#)
        transport.answer(
            .post, "/_matrix/client/v3/register", status: 200,
            body: #"{"user_id":"\#(user)","access_token":"member-token","device_id":"\#(answeredDevice)"}"#)
    }

    /// Runs one upgrade attempt of the guest `key` through the app's own runtime with the password "chosen-pw", and
    /// returns its outcome once the scene settled on it.
    static func upgrade(_ key: AccountKey, in open: OpenWindow) async -> GuestUpgradeOutcome? {
        guard let runtime = open.composition.process?.runtime else {
            Issue.record("the app has no process runtime")
            return nil
        }
        let upgrade = runtime.guestUpgrade(authenticator: NoUpgradeBrowser())
        return await open.scene.settled {
            await upgrade.attempt(key, password: Passphrase("chosen-pw"), responder: NoUpgradeStages())
        }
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
            transport.answer(.get, "/_matrix/client/versions", status: 200, body: SignInCompositionTests.oauthVersions)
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

/// An upgrade's browser: the scripted server asks for no browser stage.
private struct NoUpgradeBrowser: WebAuthenticator {
    /// No sheet can be shown.
    func authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult {
        throw .presentationUnavailable
    }
}

/// An upgrade's stages: the scripted server asks for none, so any stage is cancelled.
private struct NoUpgradeStages: UIAResponder {
    /// Cancels.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        .cancel
    }
}

/// Why the scene could not drive a sign-in.
private enum ChangePasswordSceneError: Error {
    /// The server's methods did not offer the route; the form was in this state.
    case methodNotOffered(String)
}
