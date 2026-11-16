import FabricAPI
import FabricAccount
import FabricCore
import FabricNet
import FabricTestHarness
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// Signing in with a code from another device against tuwunel's OAuth server (RFC 8628), whose device page sends the
/// person on to the stand-in for Google (audit once-and-order-3, N-1). Synapse has no OAuth server of its own, so the
/// device grant exists on tuwunel only. The person approves in the stand-in browser (`StandInBrowser`, no real browser),
/// and the proxy answers the poll that follows with 502: the grant must keep polling and sign in with that approval.
@Suite
struct DeviceGrantPollIntegrationTests {
    /// The first poll is answered "pending" by tuwunel; the person approves; the next poll is answered 502 at the proxy;
    /// the one after it, on tuwunel's 5 s interval on the executor's clock, gets the tokens. tuwunel's `whoami` confirms
    /// the session belongs to the person on the device the scope named.
    @Test func aPollThatFailsAfterTheApprovalStillSignsIn() async throws {
        let google = try await StandInIdentityProvider.shared()
        let configuration = try await google.configuration(providers: [.google], password: .notOffered, oauth: .brokered)
        try await LoginEnvironment.with(configuration: configuration) { env in
            // Arrange
            let local = String(env.alice.userID.rawValue.dropFirst().prefix { $0 != ":" })
            let server = String(env.alice.userID.rawValue.drop { $0 != ":" }.dropFirst())
            let ada = StandInAccount.named("grant-\(local)")
            try await google.addAccount(ada, to: .google)
            let metadata = try await env.oauthMetadata()
            let pauses = ManualTimeSource()
            let flows = SignInFlows(
                sender: env.coordinator, authenticator: env.browser, channel: .tests, estimate: ServerClockEstimate(time: pauses.timeSource),
                time: pauses.timeSource, jitter: .none)
            let presenter = PromptRecorder()
            let mark = try await env.proxy.logMark()

            // Act
            let grant = Task { () async -> Result<SignedInSession, OAuthFailure> in
                do throws(OAuthFailure) {
                    return .success(try await flows.signInWithDeviceGrant(metadata: metadata, on: env.homeserver, presenter: presenter))
                } catch {
                    return .failure(error)
                }
            }
            let driver = Task { () async throws -> [Duration] in
                var waits: [Duration] = []
                for step in 0..<3 {
                    guard await pauses.continuous.sleepers(atLeast: 1) == .reached, let next = pauses.continuous.nextDeadline else {
                        return waits
                    }
                    if step == 1 {
                        let prompt = try #require(presenter.prompts.first?.verificationURIComplete.flatMap(URL.init(string:)))
                        let landing = try await StandInBrowser().run(prompt, choosing: .account(ada))
                        presenter.note(landing)
                        _ = try await env.proxy.addRule(
                            ProxyMatch(method: .post, path: "^/_tuwunel/oidc/token$"),
                            .replace(ReplacementResponse(status: 502, body: .text("<html>Bad Gateway</html>"), contentType: "text/html"), forward: .never),
                            times: 1)
                    }
                    waits.append(next.after)
                    await pauses.advance(by: next.after)
                }
                if await pauses.continuous.sleepers(atLeast: 1) == .reached {
                    Issue.record("the grant polled again after the three polls expected")
                    grant.cancel()
                }
                return waits
            }
            let result = await grant.value
            driver.cancel()
            let waits = try await driver.value
            let polls = try await env.proxy.log(since: mark).filter { $0.method == "POST" && $0.path == "/_tuwunel/oidc/token" }
            guard case .success(let session) = result else {
                Issue.record("the grant ended with \(result); the browser ended at \(presenter.landings)")
                return
            }
            let owner = try await env.rawWhoami(session.tokens.access)

            // Assert
            #expect(waits == [.seconds(5), .seconds(5), .seconds(5)])
            #expect(polls.map(\.status) == [400, 502, 200])
            #expect(presenter.prompts.count == 1)
            #expect(session.userId.rawValue == ada.userID(on: server))
            #expect(owner == DeviceOwner(user: ada.userID(on: server), device: session.deviceId.rawValue))
        }
    }
}

/// Records the prompts a device grant shows.
private final class PromptRecorder: DeviceGrantPresenter {
    /// The prompts.
    private let shown = Mutex<[DeviceGrantPrompt]>([])

    /// The prompts so far.
    var prompts: [DeviceGrantPrompt] {
        shown.withLock { $0 }
    }

    /// Where the person's browser ended, for a failure's report.
    private let ended = Mutex<[BrowserLanding]>([])

    /// Where the person's browser ended so far.
    var landings: [BrowserLanding] {
        ended.withLock { $0 }
    }

    /// Records `prompt`.
    func show(_ prompt: DeviceGrantPrompt) async {
        shown.withLock { $0.append(prompt) }
    }

    /// Records where the person's browser ended.
    func note(_ landing: BrowserLanding) {
        ended.withLock { $0.append(landing) }
    }
}
