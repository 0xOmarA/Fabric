import FabricAPI
import FabricAccount
import FabricCore
import FabricTestHarness
import Foundation
import Testing

/// Legacy SSO against tuwunel through a second instance (ES 1.4.3, 4.1 "SSO through a second instance", 1.13.1):
/// the broker under test serves `/login/sso/redirect`, an upstream tuwunel with native OAuth is its identity
/// provider, the headless browser signs in on the upstream's pages as an upstream user, and the broker's
/// `loginToken` reaches Fabric through the bundle-identifier callback. Every request of Fabric and the browser's
/// visits to the broker go through the fault proxy.
@Suite(.reservedServerSlots(2), .timeLimit(.minutes(3)))
struct LegacySSOIntegrationTests {
    /// Both ways of naming the provider (the server's choice and the listed provider ID) open the matching redirect,
    /// end in a session the broker's `whoami` accepts for the same brokered user on two different devices, and
    /// exchange each callback's `loginToken` once: two sign-ins make exactly two `m.login.token` logins, and the
    /// first callback's token is refused when it is presented again. Each sign-in's `redirectUrl` names its own
    /// attempt identifier, and tuwunel's redirect keeps that query, adding the token beside it.
    @Test func ssoThroughASecondInstanceSignsInWithEitherProviderChoice() async throws {
        let upstreamVariant = InstanceVariant(suite: "w43-sso-upstream", listening: .reserved, oauth: .native)
        try await TuwunelInstance.withInstance(upstreamVariant) { upstream in
            let ada = try await upstream.registerUser(prefix: "ada")
            let brokerVariant = InstanceVariant(suite: "w43-sso", sso: .upstream(issuer: upstream.baseURL))
            try await LoginEnvironment.with(variant: brokerVariant, signingInAs: .upstream(ada)) { env in
                // Arrange
                let providerID = try await env.ssoProviderID()
                let mark = try await env.proxy.log().count

                // Act
                let chosen = try await env.flows.signInWithSSO(on: env.homeserver, provider: .homeserverChoice)
                let named = try await env.flows.signInWithSSO(on: env.homeserver, provider: .identityProvider(providerID))
                let exchanges = try await env.proxy.finishedLog(since: mark) {
                    $0.method == "POST" && $0.path == "/_matrix/client/v3/login"
                }
                let chosenOwner = try await env.rawWhoami(chosen.tokens.access)
                let namedOwner = try await env.rawWhoami(named.tokens.access)
                let presented = await env.browser.presented.map { $0.url.path() }
                let sentAttempts = await env.browser.presented.map { Self.query("redirectUrl", of: $0.url).flatMap(Self.attempt(in:)) }
                let callbacks = await env.browser.produced
                let firstToken = try #require(callbacks.first.flatMap(Self.loginToken(in:)))
                let replay: SignInFailure?
                do throws(SignInFailure) {
                    _ = try await env.flows.signIn(loginToken: firstToken, on: env.homeserver)
                    replay = nil
                } catch {
                    replay = error
                }

                // Assert
                #expect(presented == ["/_matrix/client/v3/login/sso/redirect", "/_matrix/client/v3/login/sso/redirect/\(providerID)"])
                #expect(callbacks.count == 2)
                #expect(callbacks.allSatisfy { $0.absoluteString.hasPrefix("app.fabric.mac:/sso/callback?") })
                #expect(sentAttempts.allSatisfy { $0 != nil })
                #expect(Set(sentAttempts).count == 2)
                #expect(callbacks.map { Self.attempt(in: $0.absoluteString) } == sentAttempts)
                #expect(exchanges.map(\.status) == [200, 200])
                #expect(chosenOwner == DeviceOwner(user: chosen.userId.rawValue, device: chosen.deviceId.rawValue))
                #expect(namedOwner == DeviceOwner(user: named.userId.rawValue, device: named.deviceId.rawValue))
                #expect(chosen.userId == named.userId)
                #expect(chosen.userId != env.alice.userID)
                #expect(chosen.deviceId != named.deviceId)
                #expect(chosen.api == .legacy)
                #expect(replay == .wrongCredentials)
            }
        }
    }

    /// The `loginToken` query item of a callback.
    private static func loginToken(in callback: URL) -> String? {
        query("loginToken", of: callback)
    }

    /// The query item `name` of `url`.
    private static func query(_ name: String, of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }

    /// The `attempt` query item of a `redirectUrl` or a callback.
    private static func attempt(in address: String) -> String? {
        URLComponents(string: address)?.queryItems?.first { $0.name == "attempt" }?.value
    }
}
