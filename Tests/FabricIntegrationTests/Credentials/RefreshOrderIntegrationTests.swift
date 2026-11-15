import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricNet
import FabricProtocol
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The owner's token refresh in the orders that matter (EI 1.10), each forced with the fault proxy and the manual clocks
/// against tuwunel's native OIDC server, which rotates refresh tokens for real: with a reuse grace of zero, any refresh
/// token presented twice removes the device, so "the session continues on the same device" proves the token was spent
/// once. The rule these tests hold Fabric to: one refresh per expiry; a refresh token spent once and never after the
/// server replaced it; a session that ends only when the server ends it; a failed refresh tried again at a growing pace
/// while the old token is used; a token past its lifetime refreshed before anything else carries it.
@Suite(.serialized, .scratchDirectory)
struct RefreshOrderIntegrationTests {
    /// tuwunel's token endpoint.
    static let tokenPath = "/_tuwunel/oidc/token"
    /// Tokens that outlive the test, with no reuse grace: a second spend of one refresh token removes the device.
    static let noGrace = TokenPolicy.shortLived(access: .seconds(3_600), refresh: .seconds(3_600), grace: .zero, expiredRefresh: .softLogout)

    /// tuwunel rotates the pair and its answer is held at the listener for 45 s of the coordinator's clock, past the 30 s
    /// a request waits for its first byte: Fabric waits for it (a token answer waits 120 s) instead of giving it up and
    /// resending the spent refresh token, which tuwunel's own code takes for a stolen one outside its reuse grace and
    /// removes the device for. One token request reaches tuwunel, the pair it answered is committed, and the device still
    /// answers `whoami`. The count of token requests is the oracle: with a 30 s wait the spent token went out a second time
    /// once the first exchange ended (2026-11-15), and the tuwunel of this harness answered that reuse 200 instead of
    /// removing the device, so the device alone would not show it.
    @Test func aSlowRefreshAnswerIsWaitedForAndItsRefreshTokenNeverSentTwice() async throws {
        try await SessionFixture.with(tokens: Self.noGrace) { fixture in
            // Arrange
            _ = try await fixture.proxy.addRule(.exactPath(Self.tokenPath, method: .post), .hold(name: "slow", until: .release), times: 1)
            let mark = try await fixture.logMark()
            let refresher = try fixture.owner.refresher

            // Act
            let refresh = Task { await refresher.refresh(after: .initial) }
            try await fixture.proxy.awaitPending(.holdsNamed("slow"), .exactly(1))
            await fixture.advanceCoordinator(by: .seconds(45), step: .seconds(1))
            let sentWhileHeld = try await fixture.proxy.log(since: mark).filter { $0.path == Self.tokenPath }.count
            try await fixture.proxy.release(name: "slow")
            let outcome = await refresh.value
            let owner = await fixture.whoami()

            // Assert
            #expect(sentWhileHeld == 1)
            #expect(outcome == .refreshed(try CredentialGeneration(1)))
            #expect(try await fixture.refreshes(since: mark).map(\.status) == [200])
            #expect(try owner.get().deviceId == fixture.session.deviceId)
            #expect(try await fixture.stage() == .active)
        }
    }

    /// The token expires (the listener answers it as tuwunel answers an expired one) and the refresh it calls for is held
    /// at the listener after tuwunel rotated: eight requests rejected meanwhile all wait for that one refresh, and once it
    /// is answered each is resent with the new token and succeeds. Nothing fails, no request carries the new token into a
    /// rejection, and one token request was made.
    @Test func requestsQueueBehindAHeldRefreshAndAllSucceedWithItsToken() async throws {
        try await SessionFixture.with(tokens: Self.noGrace) { fixture in
            // Arrange
            let old = try await fixture.row().access
            try await fixture.expire(old)
            _ = try await fixture.proxy.addRule(.exactPath(Self.tokenPath, method: .post), .hold(name: "refresh", until: .release), times: 1)
            let mark = try await fixture.logMark()

            // Act
            let answers = try await withThrowingTaskGroup(of: Result<GetTokenOwnerResponse, NetworkFailure>.self) { group in
                for _ in 0..<8 {
                    group.addTask { await fixture.whoami() }
                }
                try await fixture.proxy.awaitPending(.holdsNamed("refresh"), .exactly(1))
                await fixture.untilRejected(atLeast: 8)
                try await fixture.proxy.release(name: "refresh")
                return try await group.reduce(into: [Result<GetTokenOwnerResponse, NetworkFailure>]()) { $0.append($1) }
            }
            let log = try await fixture.proxy.finishedLog(since: mark)
            let new = try await fixture.row().access.revealForAuthorizationHeader()

            // Assert
            #expect(answers.count == 8)
            #expect(answers.allSatisfy { (try? $0.get().deviceId) == fixture.session.deviceId })
            #expect(log.filter { $0.path == Self.tokenPath }.map(\.status) == [200])
            #expect(log.filter { $0.status == 401 }.allSatisfy { $0.accessToken == old.revealForAuthorizationHeader() })
            #expect(log.filter { $0.accessToken == new }.allSatisfy { $0.status == 200 })
            #expect(try await fixture.stage() == .active)
        }
    }

    /// The Mac sleeps 200 s past the end of a 120 s token, and the listener now rejects that token. After the wake five
    /// requests ask for a token at once: the first request to reach the server is the one refresh, after the stable-path
    /// hold, and every request then carries the new token. No request is spent on a rejection.
    @Test func afterASleepPastTheExpiryTheRefreshIsTheFirstRequestAndTheOnlyOne() async throws {
        try await SessionFixture.with(
            tokens: .shortLived(access: .seconds(120), refresh: .seconds(3_600), grace: .zero, expiredRefresh: .softLogout)
        ) { fixture in
            // Arrange
            let owner = try fixture.owner
            owner.estimate.observe(fixture.session.tokens.issuedAt)
            try await fixture.expire(try await fixture.row().access)
            await fixture.ownerClocks.sleepMachine(for: .seconds(200))
            await fixture.observe(.wake)
            await fixture.observe(.pathUnsatisfied)
            await fixture.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
            let mark = try await fixture.logMark()

            // Act
            let answers = await withTaskGroup(of: Result<GetTokenOwnerResponse, NetworkFailure>.self) { group in
                for _ in 0..<5 {
                    group.addTask { await fixture.whoami() }
                }
                await fixture.advanceCoordinator(by: .milliseconds(5_200), step: .milliseconds(200))
                return await group.reduce(into: [Result<GetTokenOwnerResponse, NetworkFailure>]()) { $0.append($1) }
            }
            let log = try await fixture.proxy.finishedLog(since: mark)

            // Assert
            #expect(log.first?.path == Self.tokenPath)
            #expect(log.filter { $0.path == Self.tokenPath }.map(\.status) == [200])
            #expect(log.allSatisfy { $0.status != 401 })
            #expect(answers.allSatisfy { (try? $0.get().deviceId) == fixture.session.deviceId })
        }
    }

    /// The owner is killed after it committed `inFlight` and before its refresh request left (the crash point, armed for
    /// this refresh's tasks only): the next owner's first request replays the same refresh token, which the server sees
    /// for the first time. With no reuse grace the device survives only because the token was spent once.
    /// (`CredentialRefreshIntegrationTests.killBetweenTokenResponseAndCommitWithinGraceContinues` and
    /// `yieldDuringRefreshReplaysWithinGrace` are the other order: the server had rotated, and the replay comes within its
    /// grace.)
    @Test func aHandOverBeforeTheRefreshLeftSpendsTheRefreshTokenOnce() async throws {
        try await SessionFixture.with(tokens: Self.noGrace) { fixture in
            // Arrange
            let mark = try await fixture.logMark()
            let refresher = try fixture.owner.refresher
            let rule = CrashScopeRule(name: "account.afterRefreshMarkedInFlight", match: .every, action: .fail)
            let killed = await CrashPoints.withRules([rule], world: fixture.store.paths.directory) { _ in
                await refresher.refresh(after: .initial)
            }
            let afterKill = try await fixture.row()
            let sentBeforeTheKill = try await fixture.refreshes(since: mark).count

            // Act
            let next = try await fixture.changeOwner()
            let replay = await next.refresher.prepareForRequests()
            let owner = await fixture.whoami()

            // Assert
            #expect(killed == .retryLater(.cancelled))
            #expect(afterKill.refreshState == .inFlight)
            #expect(sentBeforeTheKill == 0)
            #expect(replay == .attempted(.refreshed(try CredentialGeneration(1))))
            #expect(try await fixture.refreshes(since: mark).map(\.status) == [200])
            #expect(try owner.get().deviceId == fixture.session.deviceId)
            #expect(try await fixture.stage() == .active)
        }
    }

    /// The proactive refresh at half the 120 s lifetime is answered 503, then 429 with `Retry-After: 10`: the timer asks
    /// again 2 s after the 503 and 10 s after the 429, never sooner, and the third answer is the new pair. Requests carry
    /// the old token meanwhile and none fails. The coordinator's clock moves with the owner's: it holds the token
    /// endpoint for the `Retry-After` too.
    @Test func aProactiveRefreshAnswered503Then429IsAskedAgainAtTheirPaceWhileTheOldTokenServes() async throws {
        try await SessionFixture.with(
            tokens: .shortLived(access: .seconds(120), refresh: .seconds(3_600), grace: .zero, expiredRefresh: .softLogout)
        ) { fixture in
            // Arrange
            let owner = try await fixture.changeOwner()
            let seen = try await fixture.coordinator.read(GetVersions(), scope: fixture.scope, options: ReadOptions(base: SendOptions(trace: .random())))
            owner.estimate.observe(seen.serverDate)
            let token = ProxyMatch.exactPath(Self.tokenPath, method: .post)
            _ = try await fixture.proxy.addRule(
                token, .replace(ReplacementResponse(status: 503, body: .json(["error": "temporarily_unavailable"])), forward: .never), times: 1)
            let limited = ReplacementResponse(status: 429, body: .json(["errcode": "M_LIMIT_EXCEEDED"]), headers: ["Retry-After": "10"])
            let mark = try await fixture.logMark()
            let timer = ProactiveRefreshTimer(refresher: owner.refresher, time: fixture.ownerClocks.timeSource)
            let moments = TrackedStream<RefreshMoment>.makeStream()

            // Act
            var attempts: [Int] = []
            var served: [Result<GetTokenOwnerResponse, NetworkFailure>] = []
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { await timer.run(moments.stream) }
                moments.continuation.yield(.firstSegmentCommitted)
                await timer.waitUntilParked(1)
                await fixture.ownerClocks.settle()
                // Each step, and whether it reaches the timer's deadline: a refresh the step woke has ended once the timer
                // is back waiting, so the log is read after that; a step that wakes nothing leaves nothing in flight.
                let steps: [(Duration, wakes: Bool)] = [
                    (.seconds(61), true), (.milliseconds(1_999), false), (.milliseconds(1), true), (.milliseconds(9_999), false),
                    (.milliseconds(1), true),
                ]
                for (step, wakes) in steps {
                    let parked = await timer.parkCount
                    await fixture.advanceCoordinator(by: step, step: step)
                    await fixture.ownerClocks.advance(by: step)
                    if wakes {
                        await timer.waitUntilParked(parked + 1)
                    }
                    attempts.append(try await fixture.refreshes(since: mark).count)
                    served.append(await fixture.whoami())
                    if attempts.count == 1 {
                        _ = try await fixture.proxy.addRule(token, .replace(limited, forward: .never), times: 1)
                    }
                }
                moments.continuation.finish()
                try await group.waitForAll()
            }
            let statuses = try await fixture.refreshes(since: mark).map(\.status)

            // Assert
            #expect(attempts == [1, 1, 2, 2, 3])
            #expect(statuses == [503, 429, 200])
            #expect(served.allSatisfy { (try? $0.get().deviceId) == fixture.session.deviceId })
            #expect(try await fixture.row().generation == (try CredentialGeneration(1)))
        }
    }

    /// The proactive refresh is refused for good (`invalid_grant`): the access token still works and is used, the refused
    /// refresh token is never sent again, and when the server rejects the access token the session ends softly as
    /// `refreshTokenExpired`, the cause the sign-in states, with one token request in all.
    @Test func aRefusedRefreshEndsTheSessionAtTheAccessTokensEndAsRefreshTokenExpired() async throws {
        try await SessionFixture.with(tokens: Self.noGrace) { fixture in
            // Arrange
            let owner = try fixture.owner
            owner.estimate.observe(fixture.session.tokens.issuedAt)
            await fixture.ownerClocks.advance(by: .seconds(1_801))
            try await fixture.expireRefreshGrant()
            let mark = try await fixture.logMark()

            // Act
            let refused = await owner.refresher.refreshIfDue()
            let stillServed = await fixture.whoami()
            try await fixture.expire(try await fixture.row().access)
            let ended = await fixture.whoami()
            let stage = try await fixture.stage()

            // Assert
            #expect({ if case .attempted(.retryLater) = refused { true } else { false } }())
            #expect(try stillServed.get().deviceId == fixture.session.deviceId)
            #expect(ended.networkFailure == .authentication(.notSignedIn))
            #expect(stage == .softLoggedOut(.refreshTokenExpired))
            #expect(try await fixture.refreshes(since: mark).count == 1)
        }
    }

    /// The owner that lost the account (another process took it over) never refreshes: its refresher answers
    /// `ownershipLost` without a request, and only the new owner's refresh reaches the server.
    @Test func anOwnerThatLostTheAccountNeverRefreshes() async throws {
        try await SessionFixture.with(tokens: Self.noGrace) { fixture in
            // Arrange
            let old = try fixture.owner.refresher
            let next = try await fixture.changeOwner()
            let mark = try await fixture.logMark()

            // Act
            let fenced = await old.refresh(after: .initial)
            let sentByTheOldOwner = try await fixture.refreshes(since: mark).count
            let refreshed = await next.refresher.refresh(after: .initial)

            // Assert
            #expect(fenced == .ownershipLost)
            #expect(sentByTheOldOwner == 0)
            #expect(refreshed == .refreshed(try CredentialGeneration(1)))
            #expect(try await fixture.refreshes(since: mark).map(\.status) == [200])
        }
    }
}
