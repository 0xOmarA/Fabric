import FabricAccount
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricUI
import Foundation
import Testing

/// The owner's account type for capability tests: tuwunel with the stand-in for Google (`StandInIdentityProvider`) and no
/// password login, where a person signs in through Google and has no password, so tuwunel's interactive authentication
/// offers that person exactly `[[m.login.sso]]` and serves its fallback page (`/_matrix/client/v3/auth/m.login.sso/
/// fallback/web`), which it marks complete when the provider comes back.
enum SingleSignOnAccount {
    /// The company's Google: named and branded as Google, under an issuer and a client of its own at the shared stand-in,
    /// so its log is never read by the suites that read `StandInProvider.google`'s while they run beside these
    /// (`BrowserSignInCapabilityTests` counts the provider's steps of one sign-in).
    static let provider = StandInProvider(
        issuer: "company-google", name: "Google", brand: "google", clientID: "fabric-company-google", clientSecret: "stand-in-company-google-secret")

    /// The server configuration: the company's Google alone, no password login.
    static func configuration(_ google: StandInIdentityProvider) async throws -> ServerConfiguration {
        try await google.configuration(providers: [provider], password: .notOffered)
    }

    /// The person, added to the stand-in Google of `scenario`.
    static func person(_ google: StandInIdentityProvider, on scenario: CapabilityScenario) async throws -> StandInAccount {
        let person = StandInAccount.named("ada-\(scenario.server.tenant.naming.tag)")
        try await google.addAccount(person, to: provider)
        return person
    }

    /// `person` signs in at tuwunel outside the app, as their phone does: Google in the stand-in browser, then `POST /login`
    /// with the login token tuwunel's callback carried. The first such sign-in creates the person's Matrix user. Returns
    /// that session (no password: the person has none).
    static func signInElsewhere(_ person: StandInAccount, on scenario: CapabilityScenario) async throws -> TestAccount {
        let redirect = scenario.server.tenant.serverURL.appending(path: "/_matrix/client/v3/login/sso/redirect/\(provider.clientID)")
        var components = try #require(URLComponents(url: redirect, resolvingAgainstBaseURL: false))
        components.queryItems = [URLQueryItem(name: "redirectUrl", value: "\(BuildIdentity.channel.bundleIdentifier):/sso/callback")]
        let callback = try await StandInBrowser().run(try #require(components.url), choosing: .account(person)).callback()
        let token = try #require(URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "loginToken" }?.value)
        return try await scenario.server.tenant.signIn(loginToken: token, deviceName: "Ada's phone")
    }

    /// A real single sign-on challenge of `session`'s person, as tuwunel writes it: `POST /delete_devices` of the session's
    /// own device without `auth`, which tuwunel answers 401 with its one flow, `[[m.login.sso]]`, a session it can complete
    /// through its fallback page, and the provider bound to it (nothing is deleted: the request is not authenticated).
    /// The proxy answers another request with it, so a request tuwunel would let through still meets the owner's challenge,
    /// and the page Fabric opens for it is one tuwunel completes.
    static func challenge(of session: TestAccount, on scenario: CapabilityScenario) async throws -> ReplacementResponse {
        let path = "/_matrix/client/v3/delete_devices"
        let answer = try await scenario.server.tenant.request(
            RawAdminRequest(method: .post, path: path, body: ["devices": [.string(session.deviceID.rawValue)]]), as: session)
        let root = try answer.document().root
        let stages = try root.member("flows").elements().map { flow in try flow.member("stages").elements().map { try $0.string() } }
        guard answer.status == 401, stages == [["m.login.sso"]], (try? root.member("session").string()) != nil else {
            throw SingleSignOnStepFailure.notASingleSignOnChallenge("\(answer.status) \(answer.text.prefix(300))")
        }
        return ReplacementResponse(status: 401, body: .text(answer.text))
    }
}

/// Why a single sign-on step could not be answered.
enum SingleSignOnStepFailure: Error {
    /// The sheet stopped asking before the step was answered; its state then.
    case sheetStoppedAsking(String)
    /// The server's answer was not a single sign-on challenge.
    case notASingleSignOnChallenge(String)
}

/// What the authentication sheet showed while an action confirmed through single sign-on.
struct SingleSignOnConfirmation {
    /// The first stage the sheet asked was a password.
    let passwordAsked: Bool
    /// The sheet's sentence before Continue in Browser.
    let beforeOpening: String
    /// Its sentence once the page was open, asking for Done.
    let whileOpen: String
    /// The page Continue in Browser opened.
    let page: URL
    /// Every page the window handed the default browser during the confirmation (the test copy's offscreen presentation
    /// records them and opens none).
    let openedInBrowser: [URL]
    /// The page the stand-in browser ended on after the provider.
    let landing: String
    /// The proxy log's mark just before Done: what the window sent after it is what Done sent.
    let doneMark: Int

    /// What a confirmation through tuwunel's single sign-on must show: no password stage, tuwunel's fallback page for the
    /// exchange's session as the one page handed to the browser, and the provider's round trip ending on tuwunel's
    /// completion page.
    func expectCompletedThroughTheFallbackPage() {
        #expect(!passwordAsked, "a password stage was asked of an account that has none")
        #expect(page.path() == "/_matrix/client/v3/auth/m.login.sso/fallback/web", "\(page)")
        #expect(page.query()?.contains("session=") == true, "\(page)")
        #expect(openedInBrowser == [page], "\(openedInBrowser)")
        #expect(landing.contains("<title>Authentication Complete</title>"), "\(landing.prefix(300))")
    }
}

extension CapabilityApp {
    /// Signs `person` in through the methods page's Google: the system sheet (`sheet`) finished in the stand-in browser.
    func signInThroughGoogle(_ person: StandInAccount, sheet: TestSheet) async throws -> AccountSession {
        let flow = try await continueToMethods()
        try await press("Google", on: flow, sheet: sheet)
        let callback = try await StandInBrowser().run(try sheet.openAddress(), choosing: .account(person)).callback()
        await act { sheet.returnCallback(callback) }
        return try await signedInSession()
    }

    /// Answers the authentication sheet's single sign-on step as the person would: waits for the sheet to ask, Continue in
    /// Browser, finishes the page handed to the browser in the stand-in browser as `person`, then Done. Records what the
    /// sheet said, and a password stage asked instead.
    func confirmThroughSingleSignOn(as person: StandInAccount) async throws -> SingleSignOnConfirmation {
        let stages = try session.settings.stages
        try await settle("the authentication sheet asks") { if case .asking = stages.state { true } else { false } }
        guard case .asking(let first) = stages.state else {
            throw SingleSignOnStepFailure.sheetStoppedAsking("before Continue in Browser: \(stages.state)")
        }
        guard case .completeInBrowser = first.step else {
            let password = if case .collectPassword = first.step { true } else { false }
            return SingleSignOnConfirmation(
                passwordAsked: password, beforeOpening: AuthCopy.stage(first), whileOpen: "", page: URL(filePath: "/"),
                openedInBrowser: openedInBrowser, landing: "", doneMark: try await listener.logMark())
        }
        let opened = openedInBrowser.count
        await act { stages.openBrowserPage() }
        try await settle("the fallback page handed to the browser") { openedInBrowser.count > opened }
        try await settle("Done asked") {
            if case .asking(let request) = stages.state, case .opened = request.browser { true } else { false }
        }
        guard case .asking(let open) = stages.state else {
            throw SingleSignOnStepFailure.sheetStoppedAsking("before Done: \(stages.state)")
        }
        let page = try #require(openedInBrowser.dropFirst(opened).first)
        let landing = try await Self.finish(page, as: person)
        let doneMark = try await listener.logMark()
        await act { stages.finishBrowserStep() }
        return SingleSignOnConfirmation(
            passwordAsked: false, beforeOpening: AuthCopy.stage(first), whileOpen: AuthCopy.stage(open), page: page,
            openedInBrowser: Array(openedInBrowser.dropFirst(opened)), landing: landing, doneMark: doneMark)
    }

    /// Finishes the fallback `page` in one stand-in browser as `person`: tuwunel's page links Continue with SSO by a path
    /// on its own address (`/_matrix/client/v3/login/sso/redirect/…?redirectUrl=uiaa:<session>`), which the browser
    /// returns as where the page points rather than loading it; that link is resolved against the page and followed, in
    /// the same browser, through the provider and back to tuwunel. Returns the page the run ended on.
    static func finish(_ page: URL, as person: StandInAccount) async throws -> String {
        let browser = StandInBrowser()
        var next = page
        for _ in 0..<2 {
            switch try await browser.run(next, choosing: .account(person)) {
            case .page(_, _, let body):
                return body
            case .callback(let link):
                guard link.scheme == nil, let resolved = URL(string: link.absoluteString, relativeTo: next)?.absoluteURL else {
                    return link.absoluteString
                }
                next = resolved
            }
        }
        return next.absoluteString
    }
}
