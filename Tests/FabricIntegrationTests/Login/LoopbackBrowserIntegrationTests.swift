import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNet
import FabricTestHarness
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The suite bundles' loopback browser (`AppBrowser.loopback`), the acceptance runner's stand-in for the system browser
/// session, under the shipping `SystemWebAuthenticator` and `SignInFlows`, against tuwunel whose single sign-on and OAuth
/// server go to the stand-in for Google. It is what row A3 runs the bundled app with, so these sign-ins must end in
/// sessions tuwunel itself confirms; the oracle for the browser's own walk is the server's answers, not a page it was
/// written against.
@Suite
struct LoopbackBrowserIntegrationTests {
    /// Single sign-on through the Google stand-in and OAuth through tuwunel's OAuth server and the same provider each end
    /// in a session of the stand-in account the browser was told to continue as, which tuwunel's `whoami` confirms on the
    /// device the session names; a browser told an account the provider does not list stops on the provider's page and
    /// ends the sign-in as the person closing the sheet would, without hanging.
    @Test func loopbackBrowserSignsInThroughSingleSignOnAndOAuthAndStopsForAnUnknownAccount() async throws {
        let google = try await StandInIdentityProvider.shared()
        let configuration = try await google.configuration(providers: [.google], password: .notOffered, oauth: .brokered)
        try await LoginEnvironment.with(configuration: configuration) { env in
            // Arrange
            let local = String(env.alice.userID.rawValue.dropFirst().prefix { $0 != ":" })
            let server = String(env.alice.userID.rawValue.drop { $0 != ":" }.dropFirst())
            let ada = StandInAccount.named("sso-\(local)")
            let grace = StandInAccount.named("oauth-\(local)", givenName: "Grace", familyName: "Hopper")
            try await google.addAccount(ada, to: .google)
            try await google.addAccount(grace, to: .google)
            let metadata = try await env.oauthMetadata()
            let provider = SSOProvider.identityProvider(StandInProvider.google.clientID)

            // Act
            let sso = try await Self.flows(env, continuingAs: ada.subject).signInWithSSO(on: env.homeserver, provider: provider)
            let oauth = try await Self.flows(env, continuingAs: grace.subject).signInWithOAuth(metadata: metadata, on: env.homeserver)
            let stranger: SignInFailure?
            do throws(SignInFailure) {
                _ = try await Self.flows(env, continuingAs: "sub-nobody").signInWithSSO(on: env.homeserver, provider: provider)
                stranger = nil
            } catch {
                stranger = error
            }
            let ssoOwner = try await env.rawWhoami(sso.tokens.access)
            let oauthOwner = try await env.rawWhoami(oauth.tokens.access)

            // Assert
            #expect(sso.userId.rawValue == ada.userID(on: server))
            #expect(ssoOwner == DeviceOwner(user: ada.userID(on: server), device: sso.deviceId.rawValue))
            #expect(oauth.userId.rawValue == grace.userID(on: server))
            #expect(oauthOwner == DeviceOwner(user: grace.userID(on: server), device: oauth.deviceId.rawValue))
            #expect(stranger == .cancelled)
        }
    }

    /// Sign-in flows whose browser sheet is the loopback browser continuing as `account`, over the environment's
    /// coordinator.
    @MainActor
    private static func flows(_ env: LoginEnvironment, continuingAs account: String) -> SignInFlows {
        SignInFlows(
            sender: env.coordinator, authenticator: SystemWebAuthenticator(starter: LoopbackBrowser(account: account)), channel: .release,
            estimate: ServerClockEstimate(time: env.clocks.timeSource), time: env.clocks.timeSource)
    }
}
