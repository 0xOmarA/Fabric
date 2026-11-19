import FabricAccount
import FabricAPI
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The owner's own account type: he signs in through Google single sign-on on a company server and has no password. Every
/// place the app asks the person to confirm it is them again after sign-in meets the server's own single sign-on challenge
/// here: tuwunel with the stand-in for Google (`StandInIdentityProvider`) and no password login, where Ada signed in through
/// Google, so tuwunel's interactive authentication offers exactly `[[m.login.sso]]` and serves its fallback page. The
/// authentication sheet must offer that page (never a password field Ada has no password for) and say what it waits for;
/// Continue in Browser records the page (the test copy opens nothing in the default browser), the stand-in browser
/// finishes it as Ada, Done sends the request again, and the effect is read at tuwunel.
///
/// What stands in: the identity provider, the person in the browser (`StandInBrowser`, which follows the fallback page's
/// Continue link and runs no script) and the system sheet of the first sign-in (`TestSheet`). What is real: the app as it
/// ships, tuwunel's challenge, its fallback page and its marking the stage complete when the provider comes back.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReauthenticationOnSSOCapabilityTests {
    /// Devices › Sign Out… of Ada's phone: the server asks for single sign-on, the sheet offers the page, Done removes
    /// the phone at tuwunel (its token is refused) and from the card.
    @Test func signingOutAnotherDeviceConfirmsThroughSingleSignOn() async throws {
        try await Self.run { scenario, app, ada, _ in
            // Arrange
            let phone = try await SingleSignOnAccount.signInElsewhere(ada, on: scenario)
            let pane = try await app.devicesPane()
            try await app.settle("Ada's phone in the card") { app.listedDevices(pane).contains { $0.id == phone.deviceID } }

            // Act
            await app.act { pane.requestSignOut(of: [phone.deviceID]) }
            await app.act { pane.confirmSignOut() }
            let confirmed = try await app.confirmThroughSingleSignOn(as: ada)
            try await app.settle("the phone gone from the card") { !app.listedDevices(pane).contains { $0.id == phone.deviceID } }
            let token = try await scenario.server.whoami(token: phone.accessToken)

            // Assert
            Self.expectSingleSignOnAsked(confirmed)
            #expect(token == .refused(status: 401, errcode: "M_UNKNOWN_TOKEN"))
        }
    }

    /// Change Password… on a server whose password login is off (tuwunel then reports `m.change_password` disabled): the
    /// owner has no password and the server would not sign him in with one, so the form offers no Change Password at all,
    /// rather than a control the server cannot honour.
    @Test func changingThePasswordIsNotOfferedWhereThePasswordLoginIsOff() async throws {
        try await Self.run { _, app, _, _ in
            // Arrange
            let form = try await app.openAccountInformation()

            // Act
            try await app.settle("the password row known") { form.facts.password != .unknown }
            let offer = form.facts.password

            // Assert
            #expect(offer != .change, "\(String(describing: offer))")
        }
    }

    /// Deactivate Account…: after the consent tuwunel asks for single sign-on; after Done Ada is deactivated (her phone's
    /// token is refused) and the window goes back to signing in.
    @Test func deactivatingConfirmsThroughSingleSignOn() async throws {
        try await Self.run { scenario, app, ada, _ in
            // Arrange
            let phone = try await SingleSignOnAccount.signInElsewhere(ada, on: scenario)
            let form = try await app.openAccountInformation()
            try await app.settle("Deactivate Account… offered") { form.facts.deactivate }
            await app.perform(.deactivate, on: form)
            try await app.settle("the consent") { if case .asking = form.departureSheet { true } else { false } }

            // Act
            await app.perform(.confirmDeparture(.deactivate, erase: false), on: form)
            let confirmed = try await app.confirmThroughSingleSignOn(as: ada)
            let composition = app.composition
            try await app.settle("the sign-in after the deactivation") { composition.window?.session == nil && composition.signIn != nil }
            let token = try await scenario.server.whoami(token: phone.accessToken)

            // Assert
            Self.expectSingleSignOnAsked(confirmed)
            #expect(token == .refused(status: 401, errcode: "M_UNKNOWN_TOKEN"))
        }
    }

    /// Privacy & Security › Reset Identity…: replacing the published identity makes tuwunel ask for single sign-on; after
    /// Done a new master key is published and this Mac is verified by it.
    @Test func resettingTheIdentityConfirmsThroughSingleSignOn() async throws {
        try await Self.run { scenario, app, ada, _ in
            // Arrange
            let reader = try await SingleSignOnAccount.signInElsewhere(ada, on: scenario)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            let mac = try app.device
            let before = try #require(try await scenario.server.publishedKeys(of: reader.userID, device: mac, as: reader).master)
            let actions = try app.session.settings.securityActions

            // Act
            await app.act { actions.begin(.resetIdentity) }
            if case .confirming = actions.state {
                await app.act { actions.confirm() }
            }
            let confirmed = try await app.confirmThroughSingleSignOn(as: ada)
            try await app.settle("Reset Identity ending") { if case .finished = actions.state { true } else { false } }
            try await app.settle(identity: "This Mac verified by the new identity") { $0 == .verified }
            let after = try await scenario.server.publishedKeys(of: reader.userID, device: mac, as: reader)

            // Assert
            Self.expectSingleSignOnAsked(confirmed)
            #expect(after.master?.key != before.key)
            #expect(after.deviceSignedBySelfSigning)
        }
    }

    /// Sign in another device's code: tuwunel asks for single sign-on before it issues a login token; after Done the sheet
    /// shows the code.
    @Test func aSignInCodeConfirmsThroughSingleSignOn() async throws {
        try await Self.run { _, app, ada, _ in
            // Arrange
            let tokens = try app.session.settings.loginTokens
            try await app.settle("Sign in another device offered") { tokens.offered }

            let stages = try app.session.settings.stages

            // Act
            await app.act { tokens.generate() }
            try await app.settle("the sheet asks or the request ended") {
                if case .asking = stages.state { return true }
                return tokens.state.activity != .authenticating
            }
            guard case .asking = stages.state else {
                Issue.record("the sign-in code ended without asking: \(tokens.state.activity)")
                return
            }
            let confirmed = try await app.confirmThroughSingleSignOn(as: ada)
            try await app.settle("the code shown") { if case .showing = tokens.state.activity { true } else { false } }

            // Assert
            Self.expectSingleSignOnAsked(confirmed)
        }
    }
}

// MARK: Sign in again

extension ReauthenticationOnSSOCapabilityTests {
    /// The server ends the session (`M_UNKNOWN_TOKEN` with `soft_logout` for the access token, and for any refresh, as a
    /// server whose session ended answers; the Devices card's read is the request that meets it): Sign In Again offers Google and no password field (Ada has none and the server offers
    /// none), and Google, finished in the sheet as Ada, resumes the same device.
    @Test func aSessionTheServerEndedSignsInAgainThroughGoogleNotAPassword() async throws {
        try await Self.run { _, app, ada, sheet in
            // Arrange
            let key = try app.session.surface.account.key
            let device = try app.device
            let registry = try #require(app.composition.process?.registry)
            let token = try #require(try await app.listener.log().compactMap(\.accessToken).last)
            try await app.listener.expireAccessToken(token, logout: .soft)
            _ = try await app.listener.addRule(.exactPath("/_matrix/client/v3/refresh", method: .post), .replace(Self.sessionEnded, forward: .never))
            _ = try? await app.devicesPane()
            try await app.settle("the account signed out by the server", untilAsync: {
                guard case .found(let row) = try? await registry.account(key), case .softLoggedOut = row.stage else { return false }
                return true
            })
            let actions = try #require(app.composition.bannerActions)
            await app.act { actions.perform(.reauthenticate) }
            try await app.settle("Sign In Again shown") { if case .reauthentication = (try? app.window)?.form?.kind { true } else { false } }
            guard case .reauthentication(let model) = try app.window.form?.kind else {
                Issue.record("no Sign In Again sheet")
                return
            }
            let google = try #require(model.options.singleSignOn.first)
            let opened = sheet.opened.count

            // Act
            await app.act { model.reauthenticate(singleSignOn: google) }
            try await app.settle("the browser sheet for signing in again") { sheet.isOpen && sheet.opened.count > opened }
            let callback = try await StandInBrowser().run(try sheet.openAddress(), choosing: .account(ada)).callback()
            await app.act { sheet.returnCallback(callback) }
            try await app.settle("the session resumed") { model.state == .resumed }
            let row = try await registry.account(key)

            // Assert
            #expect(!model.options.password)
            #expect(model.options.singleSignOn.count == 1)
            guard case .found(let resumed) = row else {
                Issue.record("the account left the registry")
                return
            }
            #expect(resumed.stage == .active, "\(resumed.stage)")
            #expect(resumed.deviceId == device)
        }
    }

    /// The answer of a server whose session ended: the access token is no longer valid, and the device stays.
    static let sessionEnded = ReplacementResponse(
        status: 401, body: .json(["errcode": "M_UNKNOWN_TOKEN", "error": "The session ended.", "soft_logout": true]))
}

// MARK: The owner's account type

extension ReauthenticationOnSSOCapabilityTests {
    /// Runs `body` on tuwunel with the stand-in Google and no password login (`SingleSignOnAccount`), with Ada signed in to
    /// the app through Google, as the owner signs in; `body` gets the system sheet too, for a later sign-in through it.
    static func run(
        test: String = #function, _ body: (CapabilityScenario, CapabilityApp, StandInAccount, TestSheet) async throws -> Void
    ) async throws {
        let google = try await StandInIdentityProvider.shared()
        try await CapabilityScenario.run(test: test, configuration: try await SingleSignOnAccount.configuration(google)) { scenario in
            let ada = try await SingleSignOnAccount.person(google, on: scenario)
            let sheet = TestSheet()
            let app = try await scenario.launchApp(sheet: sheet)
            _ = try await app.signInThroughGoogle(ada, sheet: sheet)
            try await body(scenario, app, ada, sheet)
        }
    }

    /// What `confirmed` must show for a place that asked again: completed through tuwunel's fallback page
    /// (`expectCompletedThroughTheFallbackPage`), and the sentences DESIGN.md 3.22.12 gives an account operation's single
    /// sign-on step: what the browser is for before the page opens, and what to do there while it is open.
    static func expectSingleSignOnAsked(_ confirmed: SingleSignOnConfirmation) {
        confirmed.expectCompletedThroughTheFallbackPage()
        #expect(confirmed.beforeOpening == "Confirm it's you in your browser.", "\(confirmed.beforeOpening)")
        #expect(confirmed.whileOpen == "Finish in your browser, then click Done.", "\(confirmed.whileOpen)")
    }
}
