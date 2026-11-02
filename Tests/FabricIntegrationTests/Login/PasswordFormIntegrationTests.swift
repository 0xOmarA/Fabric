import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestTime
import Foundation
import Testing

@testable import FabricUI

/// The sign-in and registration forms over the production executor (`SignInFlows` on the request coordinator, tuwunel
/// behind the fault proxy): the password-strength rule and the server's `M_WEAK_PASSWORD` in the registration form,
/// and a third-party identifier typed into the password sign-in (`_index.md` "Password management", "Password-based";
/// EI 1.9, ES 1.4.3). tuwunel keeps no third-party identifiers and has no password policy, so its 403 for an unknown
/// 3PID is its own answer while the weak-password refusal is the proxy's (weaker oracle, ES 4.2).
///
/// Every wait is on the forms' own state changes, which the server's answers bring, and the sign-in sheet measures its
/// reset probe's 5 s on a manual clock that never moves, so no step depends on how fast tuwunel answers; the runner's
/// watchdog is the only hang guard (docs/TESTING.md 2).
@Suite(.reservedServerSlots(1))
@MainActor
struct PasswordFormIntegrationTests {
    /// A weak password never leaves the form (no availability check, no registration request on the wire); a strong
    /// one that the server's own policy refuses with `M_WEAK_PASSWORD` brings the form back with the weak-password
    /// notice instead of a generic refusal.
    @Test func registrationFormRefusesWeakPasswordsLocallyAndShowsTheServersWeakPasswordRefusal() async throws {
        try await LoginEnvironment.with(variant: InstanceVariant(suite: "w114-weak-password")) { @MainActor env in
            // Arrange
            _ = try await env.proxy.addRule(
                .exactPath("/_matrix/client/v3/register", method: .post),
                .replace(
                    ReplacementResponse(status: 400, body: .json(["errcode": "M_WEAK_PASSWORD", "error": "Password too weak"])), forward: .never),
                times: 1)
            let form = RegistrationModel(
                backend: env.flows, accounts: NoAccountCompletion(), hosts: ValidationHosts(homeserver: env.homeserver, identityServer: nil, issuer: nil),
                stages: UIAStageModel(), deviceName: nil)
            let name = "dave\(UUID().uuidString.prefix(8).lowercased())"
            let missing = try #require(PasswordShortfall([.uppercaseLetter, .digit]))

            // Act
            form.register(username: name, password: "dave-secret", confirmation: "dave-secret")
            let local = form.state
            let sentLocally = env.sent.bodies(.get, path: "/_matrix/client/v3/register/available").count
                + env.sent.bodies(.post, path: "/_matrix/client/v3/register").count
            form.register(username: name, password: "Dave-secret-1", confirmation: "Dave-secret-1")
            let refused = await untilState(of: form) { if case .filling = $0 { true } else { false } }
            let registrations = try await env.proxy.log().filter { $0.method == "POST" && $0.path == "/_matrix/client/v3/register" }

            // Assert
            #expect(local == .filling(.passwordWeak(missing)))
            #expect(sentLocally == 0)
            #expect(refused == .filling(.failed(.weakPassword)))
            #expect(registrations.map(\.status) == [400])
            #expect(env.sent.bodies(.get, path: "/_matrix/client/v3/register/available").count == 1)
        }
    }

    /// An email address typed into the password sign-in goes out as the spec's `m.id.thirdparty` identifier with the
    /// canonical address. tuwunel answers an address bound to no account with 400 `M_UNKNOWN` (ES E18), which the
    /// sheet shows as the server's refusal; the spec's 403 for an unknown 3PID, emulated by the proxy, shows as wrong
    /// credentials like a mistyped name.
    @Test func emailSignInSendsAThirdPartyIdentifierAndAnUnknownOneIsWrongCredentials() async throws {
        try await LoginEnvironment.with(variant: InstanceVariant(suite: "w114-3pid-login")) { @MainActor env in
            // Arrange
            let model = SignInModel(backend: env.flows, accounts: NoAccountCompletion(), deviceName: nil, time: ManualTimeSource().timeSource)
            model.submitServer(env.proxy.url.absoluteString)
            let methods = await untilState(of: model) { if case .discovering = $0 { false } else { true } }
            _ = try await env.proxy.addRule(.exactPath("/_matrix/client/v3/login", method: .post), .record, times: 1)

            // Act
            model.signIn(user: " Alice@Example.org ", password: env.alice.password)
            let tuwunelEnd = await untilState(of: model) { if case .working = $0 { false } else { true } }
            _ = try await env.proxy.addRule(
                .exactPath("/_matrix/client/v3/login", method: .post),
                .replace(ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "Unknown 3PID"])), forward: .never),
                times: 1)
            model.signIn(user: "alice@example.org", password: env.alice.password)
            let specEnd = await untilState(of: model) { if case .working = $0 { false } else { true } }
            let recorded = try await env.proxy.recordedResponses()

            // Assert
            let bodies = try env.sent.bodies(.post, path: "/_matrix/client/v3/login").map { try JSONDocument.parse($0).root }
            let email = UserIdentifier.thirdParty(medium: "email", address: "alice@example.org", extensions: JSONObject())
            #expect(try bodies.map { try $0.decode(String.self, at: "type") } == ["m.login.password", "m.login.password"])
            #expect(try bodies.map { try $0.decode(UserIdentifier.self, at: "identifier") } == [email, email])
            let answer = try #require(recorded.first)
            #expect(answer.status == 400)
            #expect(try JSONDocument.parse(Array(answer.body.utf8)).root.decode(String.self, at: "errcode") == "M_UNKNOWN")
            guard case .choosing(let options, nil) = methods else {
                Issue.record("the methods page was not shown: \(methods)")
                return
            }
            #expect(options.password)
            #expect(tuwunelEnd == .choosing(options, .connection(.refused(.unknown))))
            #expect(specEnd == .choosing(options, .wrongCredentials))
        }
    }
}

/// An account completion the scenarios never reach: no session is issued, so a call is a failure of the test.
private struct NoAccountCompletion: AccountCompleting {
    /// Records the unexpected session and refuses it.
    func complete(_ grant: AccountGrant) async throws(AccountCreationFailure) -> AccountKey {
        Issue.record("a session was issued: \(grant)")
        throw .identifiers
    }
}
