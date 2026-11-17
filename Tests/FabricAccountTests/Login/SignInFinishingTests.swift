import FabricAPI
import FabricCore
import FabricJSON
import FabricTestTime
import Foundation
import Synchronization
import Testing

@testable import FabricAccount

/// The requests that finish a browser sign-in after the browser handed back (audit once-and-order-2, G1-1; lead's order
/// sign-in-finish-is-single-use): the legacy login token's exchange, and OAuth's code exchange and `whoami`. The two
/// exchanges spend a token the server accepts once: they go again on the app's growing pause (`RetryPolicy`,
/// `userVisible`: 2 s, 4 s, …) on the executor's clock only after a failure that proves they never reached the server,
/// and one that left without a readable answer ends as an uncertain end, never sent again. `whoami` goes again on any
/// failure that can pass. A final answer ends at once; a session the server made is revoked only when it can never be
/// confirmed or the person cancels. Every pause is read from the manual clock's next deadline and every order
/// is forced by the script, so nothing waits on real time. Weaker oracle: the answers are scripted; the integration
/// suite fails the same requests at tuwunel's and Synapse's proxy.
struct SignInFinishingTests {
    /// The failures a reusable request (`whoami`) meets before it is answered, in order: once and twice, each kind that can
    /// pass.
    static let passingFailures: [[NetworkFailure]] = [
        [.serverUnavailable(status: 502)],
        [.connectivity(.noPath), .outcomeUnknown(.connectionLostAfterSend)],
    ]

    /// The failures an exchange of a single-use token meets before it is answered, each proving it never reached the
    /// server: once and twice.
    static let unsentFailures: [[NetworkFailure]] = [
        [.connectivity(.refused)],
        [.connectivity(.noPath), .connectivity(.connectTimeout)],
    ]

    /// The failures after which an exchange may have spent its token at the server: a lost or timed-out answer, a 5xx.
    static let mayHaveSpent: [NetworkFailure] = [
        .outcomeUnknown(.connectionLostAfterSend), .outcomeUnknown(.timedOutAfterSend), .serverUnavailable(status: 502),
    ]

    /// The legacy SSO exchange of the callback's login token fails once or twice before it reached the server: the same
    /// token goes again after 2 s and then 4 s on the executor's clock, the browser opened once, and the page heard
    /// "finishing", "retrying" before each pause and "finishing" again once the server answered.
    @Test(arguments: unsentFailures)
    func ssoExchangeThatNeverLeftGoesAgainOnTheGrowingPause(failures: [NetworkFailure]) async throws {
        // Arrange
        let time = ManualTimeSource()
        let sender = ScriptedSender()
        for failure in failures {
            sender.script(.login, .failure(failure))
        }
        sender.script(.login, Self.login)
        let browser = await Self.ssoBrowser()
        let flows = Self.flows(sender: sender, browser: browser, time: time)
        let observer = StepRecorder()

        // Act
        let (session, pauses) = try await Self.driving(time, pauses: failures.count) {
            try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice, observer: observer)
        }

        // Assert
        let tokens = try sender.requests(.login).map { try JSONDocument.parse(try #require($0.body)).root.decode(String.self, at: "token") }
        #expect(session?.deviceId == (try DeviceId("SSODEVICE")))
        #expect(tokens == Array(repeating: "token-1", count: failures.count + 1))
        #expect(await browser.presented.count == 1)
        #expect(pauses == Array([Duration.seconds(2), .seconds(4)].prefix(failures.count)))
        #expect(observer.steps == [.finishing] + Array(repeating: .retrying, count: failures.count) + [.finishing])
    }

    /// The exchange left and its answer is lost, timed out or a 5xx: the server may have signed in with the token, so it is
    /// sent once and never again, with no pause, and the sign-in ends as an uncertain end, which the page says in its own
    /// words, never as the token being refused.
    @Test(arguments: mayHaveSpent)
    func ssoExchangeThatMayHaveSignedInIsNeverSentAgain(failure: NetworkFailure) async throws {
        // Arrange
        let time = ManualTimeSource()
        let sender = ScriptedSender()
        sender.script(.login, .failure(failure))
        sender.script(.login, Self.login)
        let flows = Self.flows(sender: sender, browser: await Self.ssoBrowser(), time: time)

        // Act
        let (ended, pauses) = await Self.failing(time, pauses: 0) { () async throws(SignInFailure) in
            _ = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)
        }

        // Assert
        #expect(ended == .finishUncertain)
        #expect(pauses.isEmpty)
        #expect(sender.requests(.login).count == 1)
    }

    /// The exchange never reaches the server, again and again: it is sent five times in all (pauses 2, 4, 8 and 16 s), then
    /// the sign-in ends with the last failure, which the page shows; nothing more is sent.
    @Test func ssoExchangeThatKeepsFailingEndsAfterAFewTries() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sender = ScriptedSender()
        sender.script(.login, .failure(.connectivity(.refused)), times: 8)
        let flows = Self.flows(sender: sender, browser: await Self.ssoBrowser(), time: time)

        // Act
        let (failure, pauses) = await Self.failing(time, pauses: 4) { () async throws(SignInFailure) in
            _ = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)
        }

        // Assert
        #expect(failure == .network(.connectivity(.refused)))
        #expect(pauses == [.seconds(2), .seconds(4), .seconds(8), .seconds(16)])
        #expect(sender.requests(.login).count == 5)
    }

    /// The first exchange's connection is still not made 50 s after the browser handed back: it goes again at 52 s and
    /// 56 s, and after the third failure the next try would start past the token's 60 s, so the sign-in ends there.
    @Test func ssoExchangeEndsWhenTheTokensLifeEnds() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sender = ScriptedSender()
        let reached = Gate()
        let release = Gate()
        sender.script(
            .login,
            .computed {
                reached.open()
                return .held(release, .failure(.connectivity(.connectTimeout)))
            })
        sender.script(.login, .failure(.connectivity(.connectTimeout)), times: 4)
        let flows = Self.flows(sender: sender, browser: await Self.ssoBrowser(), time: time)

        // Act
        let (failure, pauses) = await Self.failing(time, pauses: 2) { () async throws(SignInFailure) in
            _ = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)
        } before: {
            _ = await reached.wait()
            await time.advance(by: .seconds(50))
            release.open()
        }

        // Assert
        #expect(failure == .network(.connectivity(.connectTimeout)))
        #expect(pauses == [.seconds(2), .seconds(4)])
        #expect(sender.requests(.login).count == 3)
        #expect(time.continuous.now.offset == .seconds(56))
    }

    /// A final answer is never sent again: the server refuses the token (403 `M_FORBIDDEN`, used or expired), and the
    /// sign-in ends at once with no pause.
    @Test func ssoExchangeTheServerRefusesIsNotSentAgain() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sender = ScriptedSender()
        sender.script(.login, .failure(.rejected(.forbidden, status: 403)))
        sender.script(.login, Self.login)
        let flows = Self.flows(sender: sender, browser: await Self.ssoBrowser(), time: time)

        // Act
        let (failure, pauses) = await Self.failing(time, pauses: 0) { () async throws(SignInFailure) in
            _ = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)
        }

        // Assert
        #expect(failure == .wrongCredentials)
        #expect(pauses.isEmpty)
        #expect(sender.requests(.login).count == 1)
        #expect(time.continuous.now.offset == .zero)
    }

    /// Cancel during the pause before the second exchange: the sign-in ends as cancelled and the exchange is not sent
    /// again.
    @Test func ssoCancelledDuringThePauseSendsNothingMore() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sender = ScriptedSender()
        sender.script(.login, .failure(.connectivity(.noPath)))
        sender.script(.login, Self.login)
        let flows = Self.flows(sender: sender, browser: await Self.ssoBrowser(), time: time)

        // Act
        let (result, _) = await Self.run(time, pauses: 0, thenCancel: true) { () async -> Result<SignedInSession, SignInFailure> in
            do throws(SignInFailure) {
                return .success(try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice))
            } catch {
                return .failure(error)
            }
        }

        // Assert
        guard case .failure(let failure) = result else {
            Issue.record("a cancelled sign-in made a session")
            return
        }
        #expect(failure == .network(.cancelled))
        #expect(sender.requests(.login).count == 1)
    }

    /// OAuth: the code exchange fails once or twice before it reached the server, and `whoami` once or twice for a reason
    /// that can pass; each goes again on the growing pause, the session is confirmed, and the tokens the server issued are
    /// never revoked.
    @Test(arguments: zip(unsentFailures, passingFailures))
    func oauthExchangeAndWhoamiGoAgainOnTheGrowingPause(unsent: [NetworkFailure], failures: [NetworkFailure]) async throws {
        // Arrange
        let time = ManualTimeSource()
        let sender = ScriptedSender()
        let device = LastDevice()
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")))
        for failure in unsent {
            sender.script(.oauthToken, .failure(failure))
        }
        sender.script(.oauthToken, .value(OAuthTokenResponse(accessToken: AccessToken("access-1"), tokenType: "Bearer")))
        for failure in failures {
            sender.script(.getTokenOwner, .failure(failure))
        }
        sender.script(.getTokenOwner, Self.owner(of: device))
        let flows = Self.flows(sender: sender, browser: await Self.oauthBrowser(device: device), time: time)
        let observer = StepRecorder()

        // Act
        let (session, pauses) = try await Self.driving(time, pauses: unsent.count + failures.count) {
            try await flows.signInWithOAuth(metadata: try Self.metadata(), on: Self.homeserver, observer: observer)
        }

        // Assert
        let growing = Array([Duration.seconds(2), .seconds(4)].prefix(failures.count))
        let retrying = Array(repeating: SignInFinishStep.retrying, count: failures.count)
        #expect(session?.deviceId == device.current)
        #expect(sender.requests(.oauthToken).count == unsent.count + 1)
        #expect(Set(sender.requests(.oauthToken).map(\.text)).count == 1)
        #expect(sender.requests(.getTokenOwner).count == failures.count + 1)
        #expect(sender.requests(.oauthRevoke).isEmpty)
        #expect(pauses == growing + growing)
        #expect(observer.steps == [.finishing] + retrying + [.finishing] + retrying + [.finishing])
    }

    /// The code exchange left and its answer is lost or a 5xx: the server may have issued the tokens, so the code is sent
    /// once and never again, nothing is confirmed or revoked, and the sign-in ends as an uncertain end.
    @Test(arguments: mayHaveSpent)
    func oauthExchangeThatMayHaveIssuedTokensIsNeverSentAgain(failure: NetworkFailure) async throws {
        // Arrange
        let time = ManualTimeSource()
        let sender = ScriptedSender()
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")))
        sender.script(.oauthToken, .failure(failure))
        sender.script(.oauthToken, .value(OAuthTokenResponse(accessToken: AccessToken("access-1"), tokenType: "Bearer")))
        let flows = Self.flows(sender: sender, browser: await Self.oauthBrowser(device: LastDevice()), time: time)

        // Act
        let metadata = try Self.metadata()
        let (ended, pauses) = await Self.failing(time, pauses: 0) { () async throws(OAuthFailure) in
            _ = try await flows.signInWithOAuth(metadata: metadata, on: Self.homeserver)
        }

        // Assert
        #expect(ended == .finishUncertain)
        #expect(pauses.isEmpty)
        #expect(sender.requests(.oauthToken).count == 1)
        #expect(sender.requests(.getTokenOwner).isEmpty)
        #expect(sender.requests(.oauthRevoke).isEmpty)
    }

    /// `whoami` keeps failing until the code's window ends: only then are the issued tokens revoked (once), and the
    /// sign-in ends with the identity failure.
    @Test func oauthWhoamiThatKeepsFailingRevokesTheTokensOnlyAtTheEnd() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sender = ScriptedSender()
        let device = LastDevice()
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")))
        sender.script(.oauthToken, .value(OAuthTokenResponse(accessToken: AccessToken("access-1"), tokenType: "Bearer")))
        sender.script(.getTokenOwner, .failure(.outcomeUnknown(.timedOutAfterSend)), times: 8)
        sender.script(.oauthRevoke, .value(EmptyResponse()), times: 2)
        let flows = Self.flows(sender: sender, browser: await Self.oauthBrowser(device: device), time: time)

        // Act
        let metadata = try Self.metadata()
        let (failure, pauses) = await Self.failing(time, pauses: 4) { () async throws(OAuthFailure) in
            _ = try await flows.signInWithOAuth(metadata: metadata, on: Self.homeserver)
        }

        // Assert
        #expect(failure == .identity(.outcomeUnknown(.timedOutAfterSend)))
        #expect(pauses == [.seconds(2), .seconds(4), .seconds(8), .seconds(16)])
        #expect(sender.requests(.getTokenOwner).count == 5)
        #expect(sender.requests(.oauthRevoke).count >= 1)
    }

    /// The code exchange keeps failing: it ends with the exchange failure after a few tries, and nothing was issued, so
    /// nothing is confirmed or revoked.
    @Test func oauthExchangeThatKeepsFailingEndsWithoutWhoami() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sender = ScriptedSender()
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")))
        sender.script(.oauthToken, .failure(.connectivity(.noPath)), times: 8)
        let flows = Self.flows(sender: sender, browser: await Self.oauthBrowser(device: LastDevice()), time: time)

        // Act
        let metadata = try Self.metadata()
        let (failure, pauses) = await Self.failing(time, pauses: 4) { () async throws(OAuthFailure) in
            _ = try await flows.signInWithOAuth(metadata: metadata, on: Self.homeserver)
        }

        // Assert
        #expect(failure == .exchange(.connectivity(.noPath)))
        #expect(pauses == [.seconds(2), .seconds(4), .seconds(8), .seconds(16)])
        #expect(sender.requests(.oauthToken).count == 5)
        #expect(sender.requests(.getTokenOwner).isEmpty)
        #expect(sender.requests(.oauthRevoke).isEmpty)
    }

    /// `whoami` with the new token is refused (401): final, so the tokens are revoked at once and nothing is sent again.
    @Test func oauthWhoamiRefusedRevokesAtOnce() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sender = ScriptedSender()
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")))
        sender.script(.oauthToken, .value(OAuthTokenResponse(accessToken: AccessToken("access-1"), tokenType: "Bearer")))
        sender.script(.getTokenOwner, .failure(.rejected(.forbidden, status: 403)))
        sender.script(.oauthRevoke, .value(EmptyResponse()), times: 2)
        let flows = Self.flows(sender: sender, browser: await Self.oauthBrowser(device: LastDevice()), time: time)

        // Act
        let metadata = try Self.metadata()
        let (failure, pauses) = await Self.failing(time, pauses: 0) { () async throws(OAuthFailure) in
            _ = try await flows.signInWithOAuth(metadata: metadata, on: Self.homeserver)
        }

        // Assert
        #expect(failure == .identity(.rejected(.forbidden, status: 403)))
        #expect(pauses.isEmpty)
        #expect(sender.requests(.getTokenOwner).count == 1)
        #expect(sender.requests(.oauthRevoke).count >= 1)
    }

    /// Cancel while `whoami` waits to go again: the sign-in ends as cancelled, `whoami` is not sent again, and the tokens
    /// the server issued are still revoked, though the sign-in's own task was cancelled.
    @Test func oauthCancelledDuringThePauseRevokesTheIssuedTokens() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sender = ScriptedSender()
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")))
        sender.script(.oauthToken, .value(OAuthTokenResponse(accessToken: AccessToken("access-1"), tokenType: "Bearer")))
        sender.script(.getTokenOwner, .failure(.serverUnavailable(status: 503)), times: 2)
        sender.script(.oauthRevoke, .value(EmptyResponse()), times: 2)
        let flows = Self.flows(sender: sender, browser: await Self.oauthBrowser(device: LastDevice()), time: time)
        let metadata = try Self.metadata()

        // Act
        let (result, _) = await Self.run(time, pauses: 0, thenCancel: true) { () async -> Result<SignedInSession, OAuthFailure> in
            do throws(OAuthFailure) {
                return .success(try await flows.signInWithOAuth(metadata: metadata, on: Self.homeserver))
            } catch {
                return .failure(error)
            }
        }

        // Assert
        guard case .failure(let failure) = result else {
            Issue.record("a cancelled sign-in made a session")
            return
        }
        #expect(failure == .cancelled)
        #expect(sender.requests(.getTokenOwner).count == 1)
        #expect(sender.requests(.oauthRevoke).count >= 1)
    }

    /// Which failures go again and after what pause: no connection and a lost connection on the backoff, a timeout and a
    /// 5xx on the backoff, the server's limit at once (the coordinator holds it for the server's wait); a refusal, a
    /// rejected token, an undecodable answer, an untrusted certificate and a cancellation never. A request that spends a
    /// single-use token goes again only after a failure that proves it never left; and only a failure after it left
    /// without a readable answer may have spent it.
    @Test func onlyFailuresThatCanPassGoAgain() throws {
        // Arrange
        let second = try RetryAttempt(2)
        let passing: [(NetworkFailure, Duration)] = [
            (.connectivity(.noPath), .seconds(4)), (.connectivity(.refused), .seconds(4)), (.outcomeUnknown(.timedOutAfterSend), .seconds(4)),
            (.serverUnavailable(status: 502), .seconds(4)), (.rateLimited(retryAfter: .seconds(9)), .zero),
        ]
        let final: [NetworkFailure] = [
            .rejected(.forbidden, status: 403), .rejected(.oauth(.invalidGrant), status: 400),
            .authentication(.tokenRejected(generation: try CredentialGeneration(1), softLogout: .hard)),
            .connectivity(.tls(.certificateUntrusted)), .cancelled, .localFault(.unreadableStagedFile),
        ]

        let unsent: [NetworkFailure] = [
            .connectivity(.noPath), .connectivity(.dns), .connectivity(.refused), .connectivity(.connectTimeout), .connectivity(.tls(.handshake)),
        ]
        let left: [NetworkFailure] = [
            .outcomeUnknown(.timedOutAfterSend), .outcomeUnknown(.connectionLostAfterSend), .serverUnavailable(status: 502),
            .connectivity(.lostAfterSend), .connectivity(.networkChanged),
        ]

        // Act
        let passed = passing.map { SignInFlows.pause(after: $0.0, attempt: second, jitter: .none) }
        let ended = final.map { SignInFlows.pause(after: $0, attempt: second, jitter: .none) }
        let singleUseAgain = unsent.map { SignInFlows.pause(after: $0, attempt: second, jitter: .none, use: .singleUse) }
        let singleUseEnded = (left + [.rateLimited(retryAfter: .seconds(9))] + final).map {
            SignInFlows.pause(after: $0, attempt: second, jitter: .none, use: .singleUse)
        }
        let spent = left.map(SignInFlows.mayHaveSpent)
        let unspent = (unsent + [.rateLimited(retryAfter: nil)] + final).map(SignInFlows.mayHaveSpent)

        // Assert
        #expect(passed == passing.map(\.1))
        #expect(ended.allSatisfy { $0 == nil })
        #expect(singleUseAgain == Array(repeating: .seconds(4), count: unsent.count))
        #expect(singleUseEnded.allSatisfy { $0 == nil })
        #expect(spent.allSatisfy { $0 })
        #expect(unspent.allSatisfy { !$0 })
    }

    // MARK: Helpers

    /// The homeserver of the tests.
    private static let homeserver = try! HomeserverURL(validating: "https://example.org")

    /// A legacy login answer.
    private static let login = ScriptedAnswer.value(
        LoginResponse(userId: try! UserId("@alice:example.org"), accessToken: AccessToken("access-1"), deviceId: try! DeviceId("SSODEVICE")))

    /// The executor with exact pauses (no jitter) on `time`.
    private static func flows(sender: ScriptedSender, browser: ScriptedBrowser, time: ManualTimeSource) -> SignInFlows {
        SignInFlows(
            sender: sender, authenticator: browser, channel: .tests, estimate: ServerClockEstimate(time: time.timeSource), time: time.timeSource,
            jitter: .none)
    }

    /// A browser that hands back the SSO callback of the attempt it was opened for, with the token `token-1`.
    private static func ssoBrowser() async -> ScriptedBrowser {
        await ScriptedBrowser { request, _ in
            var callback = URLComponents(string: ScriptedBrowser.query("redirectUrl", of: request.url) ?? "")
            let items = callback?.queryItems ?? []
            callback?.queryItems = items + [URLQueryItem(name: "loginToken", value: "token-1")]
            return .success(.callback(callback?.url ?? URL(string: "\(Channel.tests.bundleIdentifier):/sso/callback")!))
        }
    }

    /// A browser that hands back the OAuth callback of the attempt it was opened for, recording the scope's device.
    private static func oauthBrowser(device: LastDevice) async -> ScriptedBrowser {
        await ScriptedBrowser { request, index in
            let state = ScriptedBrowser.query("state", of: request.url) ?? ""
            device.record(ScriptedBrowser.query("scope", of: request.url)?.components(separatedBy: "device:").last)
            return .success(.callback(URL(string: "\(Channel.tests.bundleIdentifier):/oauth/callback?state=\(state)&code=code-\(index)")!))
        }
    }

    /// A `whoami` answer naming the device the authorisation asked for.
    private static func owner(of device: LastDevice) -> ScriptedAnswer {
        .computed {
            .value(GetTokenOwnerResponse(userId: try! UserId("@alice:example.org"), deviceId: device.current))
        }
    }

    /// Authorisation server metadata with registration.
    private static func metadata() throws -> AuthServerMetadata {
        AuthServerMetadata(
            issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
            tokenEndpoint: try EndpointURL("https://auth.example.org/token"),
            revocationEndpoint: try EndpointURL("https://auth.example.org/revoke"),
            registrationEndpoint: try EndpointURL("https://auth.example.org/register"),
            grantTypesSupported: ["authorization_code", "refresh_token"])
    }

    /// Runs `body` while moving `time` through `pauses` pauses, each by exactly the pause the executor waits; returns the
    /// value and the pauses.
    private static func driving<Value: Sendable>(
        _ time: ManualTimeSource, pauses: Int, _ body: @escaping @Sendable () async throws -> Value
    ) async throws -> (Value?, [Duration]) {
        let (result, waited) = await run(time, pauses: pauses) { () async -> Result<Value, any Error> in
            do {
                return .success(try await body())
            } catch {
                return .failure(error)
            }
        }
        return (try result.get(), waited)
    }

    /// Runs `body`, which must fail, after `before`, while moving `time` through `pauses` pauses; returns its failure and
    /// the pauses.
    private static func failing<Failure: Error & Sendable>(
        _ time: ManualTimeSource, pauses: Int, _ body: @escaping @Sendable () async throws(Failure) -> Void,
        before: @escaping @Sendable () async -> Void = {}
    ) async -> (Failure?, [Duration]) {
        let (result, waited) = await run(time, pauses: pauses, before: before) { () async -> Result<Void, Failure> in
            do throws(Failure) {
                try await body()
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        guard case .failure(let failure) = result else {
            return (nil, waited)
        }
        return (failure, waited)
    }

    /// Runs `body` while a driver runs `before`, then moves `time` through `pauses` pauses of the executor and, with
    /// `thenCancel`, cancels `body` once it sleeps again; without it, a sleep after the expected pauses is an issue and
    /// cancels `body`. The driver is cancelled when `body` ends, so a sign-in that ends without the pauses the test
    /// expected ends the test too (with fewer pauses), and one that keeps pausing is stopped: neither leaves the test
    /// waiting.
    private static func run<Value: Sendable>(
        _ time: ManualTimeSource, pauses: Int, thenCancel: Bool = false, before: @escaping @Sendable () async -> Void = {},
        _ body: @escaping @Sendable () async -> Value
    ) async -> (Value, [Duration]) {
        let work = Task { await body() }
        let driver = Task { () async -> [Duration] in
            await before()
            let waited = await advance(time, through: pauses)
            if waited.count == pauses, await time.continuous.sleepers(atLeast: 1) == .reached {
                if !thenCancel {
                    Issue.record("the sign-in slept again after the \(pauses) pauses expected")
                }
                work.cancel()
            }
            return waited
        }
        let value = await work.value
        driver.cancel()
        return (value, await driver.value)
    }

    /// Waits for each of `count` sleeps of the executor and moves `time` to its deadline; returns how far each was. Ends
    /// early when the calling task is cancelled.
    private static func advance(_ time: ManualTimeSource, through count: Int) async -> [Duration] {
        var waited: [Duration] = []
        for _ in 0..<count {
            guard await time.continuous.sleepers(atLeast: 1) == .reached, let next = time.continuous.nextDeadline else {
                break
            }
            waited.append(next.after)
            await time.advance(by: next.after)
        }
        return waited
    }
}

/// The steps an observer heard, in order.
private final class StepRecorder: SignInFinishObserver {
    /// The steps.
    private let heard = Mutex<[SignInFinishStep]>([])

    /// The steps so far.
    var steps: [SignInFinishStep] {
        heard.withLock { $0 }
    }

    /// Records `step`.
    func finishing(_ step: SignInFinishStep) async {
        heard.withLock { $0.append(step) }
    }
}
