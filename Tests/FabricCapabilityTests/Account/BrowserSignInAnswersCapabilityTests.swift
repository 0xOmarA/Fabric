import FabricAPI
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

/// What the sign-in page says when a browser sign-in is refused (audit test-strength-3, B18, B19, B21), with the app as
/// it ships against tuwunel whose identity provider is the stand-in for Google, and the stand-in's pages walked by
/// `StandInBrowser` (no real browser, no real sheet: `TestSheet`).
///
/// What is real: the app, tuwunel's single sign-on and its login token, and its OAuth server's metadata. What stands in:
/// Google, the sheet and the person, and, for the OAuth refusals, the authorisation server's refusal itself: the stand-in
/// answers the authorization request with the error and the attempt's own `state` as MAS does (RFC 6749 4.1.2.1), which
/// tuwunel never sends, through a proxy rewrite of the server's `authorization_endpoint`.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct BrowserSignInAnswersCapabilityTests {
    /// The person comes back from the identity provider (the stand-in's second provider, so this suite never adds to the
    /// requests `BrowserSignInCapabilityTests` counts at the Google stand-in while both run), but the server refuses the
    /// login token (403 `M_FORBIDDEN`): here because it was
    /// used already, the same answer a token that expired on the server's Continue page gets. On a server that offers only
    /// single sign-on, the page says the sign-in took too long, offers Try Again, and mentions no password; no session.
    @Test func aSingleSignOnTokenTheServerRefusesSaysTheSignInTookTooLong() async throws {
        let google = try await StandInIdentityProvider.shared()
        let configuration = try await google.configuration(providers: [.workDirectory], password: .notOffered)
        try await CapabilityScenario.run(configuration: configuration) { scenario in
            // Arrange
            let ada = StandInAccount.named("ada-\(scenario.server.tenant.naming.tag)")
            try await google.addAccount(ada, to: .workDirectory)
            let sheet = TestSheet()
            let app = try await scenario.launchApp(sheet: sheet)
            let flow = try await app.continueToMethods()
            try await app.press(StandInProvider.workDirectory.name, on: flow, sheet: sheet)
            let callback = try await StandInBrowser().run(try sheet.openAddress(), choosing: .account(ada)).callback()
            let token = try #require(Self.query("loginToken", of: callback))
            _ = try await HarnessHTTP(baseURL: scenario.server.tenant.serverURL).send(
                RawAdminRequest(method: .post, path: Self.loginPath, body: ["type": "m.login.token", "token": .string(token)])
            ).requiring(status: 200..<300, path: "login")
            let mark = try await app.listener.logMark()

            // Act
            await app.act { sheet.returnCallback(callback) }
            try await app.settle("the methods page after the refusal") { app.methodsShown(by: flow) != nil }
            let shown = app.methodsShown(by: flow)
            let lines = Self.noticeLines(of: await app.drawnPage(of: flow))
            let logins = try await app.listener.log(since: mark).filter { $0.method == "POST" && $0.path == Self.loginPath }

            // Assert
            #expect(shown == MethodsShown(notice: .browserSignInExpired))
            #expect(lines.map(\.text) == ["That sign-in took too long. Sign in again."])
            #expect(lines.first?.links == [SetupCopy.tryAgain])
            #expect(lines.allSatisfy { !$0.text.lowercased().contains("password") })
            #expect(logins.map(\.status) == [403])
            #expect(app.composition.window?.session == nil)
        }
    }

    /// An authorisation server that refuses an OAuth sign-in sends the browser back with its error and the attempt's own
    /// state; the page says which kind it is: the person declined (`access_denied`), the server is having trouble
    /// (`temporarily_unavailable`, `server_error`, with Try Again), or the server refused for a reason of its own
    /// (`invalid_scope`, naming it). No token is exchanged or confirmed, and no session exists.
    @Test(arguments: [
        ("access_denied", SignInNotice.declined), ("temporarily_unavailable", .authorizationServerTrouble), ("server_error", .authorizationServerTrouble),
        ("invalid_scope", .refusedByServer(.invalidScope)),
    ])
    func eachOAuthRefusalSaysWhatItIs(error: String, notice: SignInNotice) async throws {
        let google = try await StandInIdentityProvider.shared()
        let configuration = try await google.configuration(providers: [.google], password: .offered, oauth: .brokered)
        try await CapabilityScenario.run(configuration: configuration) { scenario in
            // Arrange
            let ada = StandInAccount.named("ada-\(scenario.server.tenant.naming.tag)")
            let refusing = try await google.answerAuthorize(on: "refusing-\(scenario.server.tenant.naming.tag)", with: error)
            let sheet = TestSheet()
            let app = try await scenario.launchApp(sheet: sheet)
            _ = try await app.listener.addRule(
                .exactPath(Self.authMetadataPath, method: .get), .rewrite([.set(path: "authorization_endpoint", value: .string(refusing.absoluteString))]))
            let flow = try await app.continueToMethods()
            let mark = try await app.listener.logMark()

            // Act
            try await app.pressOAuth(on: flow, sheet: sheet)
            let address = try sheet.openAddress()
            let callback = try await StandInBrowser().run(address, choosing: .account(ada)).callback()
            await app.act { sheet.returnCallback(callback) }
            try await app.settle("the methods page after the refusal") { app.methodsShown(by: flow) != nil }
            let shown = app.methodsShown(by: flow)
            let lines = Self.noticeLines(of: await app.drawnPage(of: flow))
            let finishing = try await app.listener.log(since: mark).filter { $0.path.hasSuffix("/token") || $0.path == Self.whoamiPath }

            // Assert
            #expect(address.absoluteString.hasPrefix(refusing.absoluteString))
            #expect(Self.query("error", of: callback) == error)
            #expect(Self.query("state", of: callback) == Self.query("state", of: address))
            #expect(shown == MethodsShown(notice: notice))
            #expect(lines.map(\.text) == [AuthCopy.notice(notice)])
            #expect(lines.allSatisfy { !$0.text.contains("not allowed") })
            #expect(finishing.isEmpty)
            #expect(app.composition.window?.session == nil)
        }
    }

    /// A server that offers OAuth but advertises only versions before v1.15 is asked for MSC2967's scope names, which it
    /// knows from before the specification (audit test-strength-3, B21): the authorisation address the sheet opens names
    /// `urn:matrix:org.matrix.msc2967.client:api:*` and exactly one MSC2967 device token, and no stable token.
    @Test func aServerAdvertisingOnlyOlderVersionsIsAskedTheOlderScopeNames() async throws {
        let google = try await StandInIdentityProvider.shared()
        let configuration = try await google.configuration(providers: [.google], password: .offered, oauth: .brokered)
        try await CapabilityScenario.run(configuration: configuration) { scenario in
            // Arrange
            let sheet = TestSheet()
            let app = try await scenario.launchApp(sheet: sheet)
            _ = try await app.listener.addRule(
                .exactPath("/_matrix/client/versions", method: .get), .rewrite([.set(path: "versions", value: ["v1.12", "v1.13", "v1.14"])]))
            let flow = try await app.continueToMethods()

            // Act
            try await app.pressOAuth(on: flow, sheet: sheet)
            let scope = Self.query("scope", of: try sheet.openAddress())?.split(separator: " ").map(String.init) ?? []
            await app.act { sheet.close() }

            // Assert
            #expect(scope.contains("urn:matrix:org.matrix.msc2967.client:api:*"))
            #expect(scope.filter { $0.hasPrefix("urn:matrix:org.matrix.msc2967.client:device:") }.count == 1)
            #expect(!scope.contains { $0.hasPrefix("urn:matrix:client:") })
        }
    }

    // MARK: Helpers

    /// `POST /login`.
    private static let loginPath = "/_matrix/client/v3/login"
    /// `GET /account/whoami`.
    private static let whoamiPath = "/_matrix/client/v3/account/whoami"
    /// `GET /auth_metadata`.
    private static let authMetadataPath = "/_matrix/client/v1/auth_metadata"

    /// The weather lines and refusals a page shows, with the titles of their links.
    private static func noticeLines(of page: SetupPage) -> [(text: String, links: [String])] {
        page.parts.compactMap { part -> (text: String, links: [String])? in
            switch part {
            case .notice(.weather(let text, let links)): (text, links.map(\.title))
            case .notice(.refusal(let text)): (text, [])
            default: nil
            }
        }
    }

    /// The query item `name` of `url`.
    private static func query(_ name: String, of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}
