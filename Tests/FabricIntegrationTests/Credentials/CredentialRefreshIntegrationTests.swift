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

/// The owner's token refresher against tuwunel's native OIDC server (EI 1.10, 1.11, ES 1.4.4; C48, C57, C58,
/// attacks R1-B11, R1-P12, R2-PERFORMANCE-06). L1: tuwunel rotates the refresh tokens and enforces their reuse
/// grace (and revokes the device on a reuse outside it); a token's lifetime ends when the test says, at the fault
/// proxy, which answers as tuwunel answers an expired token (`SessionFixture.expire`), so no test waits for a
/// lifetime. Every request passes the proxy, whose log is the oracle for what was sent.
///
/// Serialized: the tests share one account's refresh state through the fixture's proxy rules. The kill test arms its
/// crash point for its own refresh's tasks only (`CrashPoints.withRules`), so no other refresher of the process stops.
@Suite(.serialized, .scratchDirectory)
struct CredentialRefreshIntegrationTests {
    /// Eight requests rejected together with one expired token cause exactly one refresh, in each of three
    /// expiry cycles, with `refresh_token_reuse_grace = 0` and reuse revocation on: a second spend of one
    /// refresh token would revoke the device and fail every later request (C57).
    @Test func concurrent401sProduceExactlyOneRefresh() async throws {
        try await SessionFixture.with(tokens: .shortLived(access: .seconds(3_600), refresh: .seconds(3_600), grace: .zero, expiredRefresh: .softLogout)) {
            fixture in
            // Arrange
            let mark = try await fixture.logMark()

            // Act
            var cycles: [[Result<GetTokenOwnerResponse, NetworkFailure>]] = []
            for _ in 0..<3 {
                try await fixture.expire(try await fixture.row().access)
                cycles.append(
                    await withTaskGroup(of: Result<GetTokenOwnerResponse, NetworkFailure>.self) { group in
                        for _ in 0..<8 {
                            group.addTask { await fixture.whoami() }
                        }
                        return await group.reduce(into: []) { $0.append($1) }
                    })
            }
            let refreshes = try await fixture.refreshes(since: mark)
            let row = try await fixture.row()
            let stage = try await fixture.stage()

            // Assert
            #expect(refreshes.count == 3)
            #expect(refreshes.allSatisfy { $0.status == 200 })
            #expect(row.generation == (try CredentialGeneration(3)))
            #expect(stage == .active)
            for cycle in cycles {
                #expect(cycle.count == 8)
                #expect(cycle.allSatisfy { (try? $0.get().deviceId) == fixture.session.deviceId })
            }
        }
    }

    /// A read that took the old token before the refresh and goes out only after the refresh committed the next
    /// generation (it waited for the account's one authentication slot, which the refresh held), and an identical read
    /// with the new token asked for while the old one is on the wire: the new read never takes the old one's answer,
    /// so the old one's 401 rejects the old token alone and the refresh that already happened is the only one. A read
    /// with the new token that joined the old one's exchange took its 401 as a rejection of the new token and refreshed
    /// again (four refreshes in three cycles of `concurrent401sProduceExactlyOneRefresh` on a loaded Mac, 2026-11-15).
    @Test func readWithTheNewTokenNeverTakesTheOldTokensRejection() async throws {
        try await SessionFixture.with(tokens: .shortLived(access: .seconds(3_600), refresh: .seconds(3_600), grace: .zero, expiredRefresh: .softLogout)) {
            fixture in
            // Arrange
            let old = try await fixture.row().access.revealForAuthorizationHeader()
            let whoami = ProxyMatch(method: .get, path: "^/_matrix/client/v3/account/whoami$", token: old)
            let rejected = ReplacementResponse(
                status: 401, body: .json(["errcode": "M_UNKNOWN_TOKEN", "error": "Token expired", "soft_logout": true]))
            _ = try await fixture.proxy.addRule(.exactPath("/_tuwunel/oidc/token", method: .post), .hold(name: "refresh", until: .release), times: 1)
            _ = try await fixture.proxy.addRule(whoami, .hold(name: "old", until: .release), times: 1)
            _ = try await fixture.proxy.addRule(whoami, .replace(rejected, forward: .after), times: 1)
            let mark = try await fixture.logMark()
            let refresher = try fixture.owner.refresher

            // Act
            let refresh = Task { await refresher.refresh(after: .initial, reported: .soft) }
            try await fixture.proxy.awaitPending(.holdsNamed("refresh"), .exactly(1))
            let first = fixture.clocks.activity.root("test.oldRead") { await fixture.whoami() }
            await fixture.clocks.settle()
            try await fixture.proxy.release(name: "refresh")
            let refreshed = await refresh.value
            try await fixture.proxy.awaitPending(.holdsNamed("old"), .exactly(1))
            let second = fixture.clocks.activity.root("test.newRead") { await fixture.whoami() }
            await fixture.clocks.settle()
            try await fixture.proxy.release(name: "old")
            let firstAnswer = await first.value
            let secondAnswer = await second.value
            let refreshes = try await fixture.refreshes(since: mark)
            let row = try await fixture.row()

            // Assert
            #expect(refreshed == .refreshed(try CredentialGeneration(1)))
            #expect(refreshes.map(\.status) == [200])
            #expect(row.generation == (try CredentialGeneration(1)))
            #expect((try? firstAnswer.get().deviceId) == fixture.session.deviceId)
            #expect((try? secondAnswer.get().deviceId) == fixture.session.deviceId)
            #expect(try await fixture.stage() == .active)
        }
    }

    /// A process killed after the token response arrived and before its commit (the crash point, armed for this
    /// refresh's tasks only, fails the commit) leaves `refresh_state = inFlight`; the next owner replays the same refresh token first, inside
    /// tuwunel's reuse grace, gets the reissued pair and continues on the same device (C57, R1-P12).
    @Test func killBetweenTokenResponseAndCommitWithinGraceContinues() async throws {
        try await SessionFixture.with(tokens: .shortLived(access: .seconds(3_600), refresh: .seconds(3_600), grace: .seconds(86_400), expiredRefresh: .softLogout)) {
            fixture in
            // Arrange
            let mark = try await fixture.logMark()
            let refresher = try fixture.owner.refresher
            let rule = CrashScopeRule(name: "account.afterTokenResponseBeforeCommit", match: .every, action: .fail)
            var faults: [CrashScopeFault] = []
            let killed = await CrashPoints.withRules([rule], world: fixture.store.paths.directory) { scope in
                let outcome = await refresher.refresh(after: .initial)
                faults = scope.faults
                return outcome
            }
            let afterKill = try await fixture.row()

            // Act
            let next = try await fixture.changeOwner()
            let replay = await next.refresher.prepareForRequests()
            let owner = await fixture.whoami()
            let row = try await fixture.row()

            // Assert
            #expect(killed == .retryLater(.cancelled))
            #expect(faults.isEmpty)
            #expect(afterKill.refreshState == .inFlight)
            #expect(afterKill.generation == .initial)
            #expect(replay == .attempted(.refreshed(try CredentialGeneration(1))))
            #expect(try owner.get().deviceId == fixture.session.deviceId)
            #expect(row.refreshState == .idle)
            #expect(row.refresh != afterKill.refresh)
            #expect(try await fixture.stage() == .active)
            #expect(try await fixture.refreshes(since: mark).map(\.status) == [200, 200])
        }
    }

    /// A yield while the refresh answer is held at the listener (tuwunel already rotated the pair) waits 5 s on the
    /// owner's clock, abandons it with `inFlight` committed, and the next owner replays the same refresh token first,
    /// inside the grace window, on the same device (R1-P12).
    @Test func yieldDuringRefreshReplaysWithinGrace() async throws {
        try await SessionFixture.with(tokens: .shortLived(access: .seconds(3_600), refresh: .seconds(3_600), grace: .seconds(86_400), expiredRefresh: .softLogout)) {
            fixture in
            // Arrange
            let before = try await fixture.proxy.counters().requests["POST /_tuwunel/oidc/token"] ?? 0
            _ = try await fixture.proxy.addRule(.exactPath("/_tuwunel/oidc/token", method: .post), .hold(name: "refresh", until: .release), times: 1)
            let refresher = try fixture.owner.refresher

            // Act
            let finish = try await withThrowingTaskGroup(of: InFlightFinish?.self) { group -> InFlightFinish? in
                group.addTask {
                    _ = await refresher.refresh(after: .initial)
                    return nil
                }
                try await fixture.proxy.awaitPending(.holdsNamed("refresh"), .exactly(1))
                group.addTask { await refresher.finishInFlight(within: .seconds(5)) }
                await fixture.ownerClocks.continuous.sleepers(atLeast: 1)
                await fixture.ownerClocks.advance(by: .seconds(5))
                return try await group.reduce(into: [InFlightFinish]()) { found, next in next.map { found.append($0) } }.first
            }
            let afterYield = try await fixture.row()
            let next = try await fixture.changeOwner()
            let replay = await next.refresher.prepareForRequests()
            let owner = await fixture.whoami()

            // Assert
            #expect(finish == .abandoned)
            #expect(afterYield.refreshState == .inFlight)
            #expect(replay == .attempted(.refreshed(try CredentialGeneration(1))))
            #expect(try owner.get().deviceId == fixture.session.deviceId)
            #expect(try await fixture.stage() == .active)
            #expect(try await fixture.proxy.counters().requests["POST /_tuwunel/oidc/token"].map { $0 - before } == 2)
        }
    }

    /// After a wake whose path flaps, the refresh of an expired token waits until the path has been satisfied
    /// for 5 s on the coordinator's clock, then goes out once, and the rejected request completes (R1-B11). Once the
    /// rejection reached the coordinator, the test waits for the refresh's next step on the coordinator's clock: its
    /// wait at the stable-path gate, or the deadline watch of its exchange had it gone out at once.
    @Test func wakeWithExpiredTokenWaitsForStablePath() async throws {
        try await SessionFixture.with(tokens: .shortLived(access: .seconds(3_600), refresh: .seconds(3_600), grace: .seconds(86_400), expiredRefresh: .softLogout)) {
            fixture in
            // Arrange
            try await fixture.expire(try await fixture.row().access)
            let mark = try await fixture.logMark()
            await fixture.observe(.wake)
            await fixture.observe(.pathUnsatisfied)
            await fixture.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
            await fixture.observe(.pathUnsatisfied)
            await fixture.observe(.pathSatisfied(PrimaryInterface(name: "en0")))

            // Act
            let observed = try await withThrowingTaskGroup(of: Result<GetTokenOwnerResponse, NetworkFailure>?.self) { group -> WakeRun in
                group.addTask { await fixture.whoami() }
                await fixture.untilRejected(atLeast: 1)
                let step = await Self.refreshStep(on: fixture.clocks)
                await fixture.advanceCoordinator(by: .milliseconds(4_800), step: .milliseconds(200))
                let before = try await fixture.refreshes(since: mark).count
                await fixture.advanceCoordinator(by: .milliseconds(400), step: .milliseconds(200))
                return WakeRun(step: step, refreshesBeforeHold: before, owner: try await group.next() ?? nil)
            }
            let refreshes = try await fixture.refreshes(since: mark)

            // Assert
            #expect(observed.step == .heldForStablePath)
            #expect(observed.refreshesBeforeHold == 0)
            #expect(try observed.owner?.get().deviceId == fixture.session.deviceId)
            #expect(refreshes.map(\.status) == [200])
            #expect(try await fixture.stage() == .active)
        }
    }

    /// When the homeserver-clock estimate shows the token past its whole lifetime at wake, the owner's first
    /// request is the refresh, after the stable-path hold, and no request is spent on a certain 401.
    @Test func tokenKnownExpiredAtWakeRefreshesFirstAfterStablePath() async throws {
        try await SessionFixture.with(tokens: .shortLived(access: .seconds(120), refresh: .seconds(3_600), grace: .seconds(86_400), expiredRefresh: .softLogout)) {
            fixture in
            // Arrange
            let owner = try fixture.owner
            owner.estimate.observe(fixture.session.tokens.issuedAt)
            await fixture.ownerClocks.sleepMachine(for: .seconds(200))
            await fixture.observe(.wake)
            await fixture.observe(.pathUnsatisfied)
            await fixture.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
            let mark = try await fixture.logMark()

            // Act
            let observed = try await withThrowingTaskGroup(of: RefreshPreparation?.self) { group -> WakePreparation in
                group.addTask { await owner.refresher.prepareForRequests() }
                await fixture.advanceCoordinator(by: .milliseconds(4_800), step: .milliseconds(200))
                let before = try await fixture.proxy.log(since: mark).count
                await fixture.advanceCoordinator(by: .milliseconds(400), step: .milliseconds(200))
                let preparation = try await group.next() ?? nil
                return WakePreparation(preparation: preparation, requestsBeforeHold: before)
            }
            let whoami = await fixture.whoami()
            let log = try await fixture.proxy.finishedLog(since: mark)

            // Assert
            #expect(observed.requestsBeforeHold == 0)
            #expect(observed.preparation == .attempted(.refreshed(try CredentialGeneration(1))))
            #expect(log.first?.path.hasPrefix("/_tuwunel/oidc/token") == true)
            #expect(log.allSatisfy { $0.status != 401 })
            #expect(try whoami.get().deviceId == fixture.session.deviceId)
        }
    }

    /// The schedule one owner committed at sign-in fires in a fresh owner: once its estimate (fed by a `Date` it
    /// saw itself) passes half the lifetime, the owner's proactive timer refreshes at a quiet moment, and the
    /// proxy sees no 401 (integration variant of R2-PERFORMANCE-06).
    @Test func proactiveRefreshScheduleSurvivesOwnerChange() async throws {
        try await SessionFixture.with(tokens: .shortLived(access: .seconds(120), refresh: .seconds(3_600), grace: .seconds(86_400), expiredRefresh: .softLogout)) {
            fixture in
            // Arrange
            let owner = try await fixture.changeOwner()
            let seen = try await fixture.coordinator.read(
                GetVersions(), scope: fixture.scope, options: ReadOptions(base: SendOptions(trace: .random())))
            owner.estimate.observe(seen.serverDate)
            let mark = try await fixture.logMark()
            let timer = ProactiveRefreshTimer(refresher: owner.refresher, time: fixture.ownerClocks.timeSource)
            let moments = TrackedStream<RefreshMoment>.makeStream()
            let feed = moments.continuation
            var schedules = owner.refresher.scheduleChanges().makeAsyncIterator()

            // Act
            let schedule = await withTaskGroup(of: Void.self) { group -> TokenSchedule? in
                group.addTask { await timer.run(moments.stream) }
                feed.yield(.firstSegmentCommitted)
                await timer.waitUntilParked(1)
                await fixture.ownerClocks.settle()
                await fixture.ownerClocks.advance(by: .seconds(61))
                let next = await schedules.next()
                feed.finish()
                await group.waitForAll()
                return next
            }
            let log = try await fixture.proxy.finishedLog(since: mark)
            let row = try await fixture.row()

            // Assert
            #expect(log.filter { $0.path.hasPrefix("/_tuwunel/oidc/token") }.map(\.status) == [200])
            #expect(log.allSatisfy { $0.status != 401 })
            #expect(row.generation == (try CredentialGeneration(1)))
            #expect(schedule == row.schedule)
            #expect(row.access != fixture.session.tokens.access)
        }
    }

    /// 503, an HTML 502 and a connection dropped after forwarding at the token endpoint never end the session:
    /// the first two are `retryLater` with the session `active` and the tokens kept; the dropped answer is
    /// resent at once with the same refresh token and tuwunel's grace reissues it (C58, R1-P12). Each attempt comes
    /// after the pause the failure before it set: 2 s, then 4 s on the owner's clock.
    @Test func tokenEndpointTransientFailuresNeverEndSession() async throws {
        try await SessionFixture.with(tokens: .shortLived(access: .seconds(3_600), refresh: .seconds(3_600), grace: .seconds(86_400), expiredRefresh: .softLogout)) {
            fixture in
            // Arrange
            let token = ProxyMatch.exactPath("/_tuwunel/oidc/token", method: .post)
            _ = try await fixture.proxy.addRule(
                token, .replace(ReplacementResponse(status: 503, body: .json(["error": "temporarily_unavailable"])), forward: .never), times: 1)
            let refresher = try fixture.owner.refresher

            // Act
            let unavailable = await refresher.refresh(after: .initial)
            let stageAfter503 = try await fixture.stage()
            await fixture.ownerClocks.advance(by: .seconds(2))
            _ = try await fixture.proxy.addRule(
                token, .replace(ReplacementResponse(status: 502, body: .text("<html>Bad Gateway</html>"), contentType: "text/html"), forward: .never),
                times: 1)
            let badGateway = await refresher.refresh(after: .initial)
            let rowAfterFailures = try await fixture.row()
            await fixture.ownerClocks.advance(by: .seconds(4))
            _ = try await fixture.proxy.addRule(token, .dropAfterForward, times: 1)
            let dropped = await refresher.refresh(after: .initial)
            let owner = await fixture.whoami()

            // Assert
            #expect(unavailable.failureClass == .serverTransient)
            #expect(badGateway.failureClass == .serverTransient)
            #expect(stageAfter503 == .active)
            #expect(rowAfterFailures.generation == .initial)
            #expect(rowAfterFailures.access == fixture.session.tokens.access)
            #expect(dropped == .refreshed(try CredentialGeneration(1)))
            #expect(try owner.get().deviceId == fixture.session.deviceId)
            #expect(try await fixture.stage() == .active)
        }
    }

    /// A launch with no network and a token past its lifetime sends nothing while offline; once the path is
    /// back, the first request's 401 causes one refresh after the stable-path hold and the session continues on
    /// the same device (C58).
    @Test func offlineLaunchPastTtlKeepsSession() async throws {
        try await SessionFixture.with(tokens: .shortLived(access: .seconds(3_600), refresh: .seconds(3_600), grace: .seconds(86_400), expiredRefresh: .softLogout)) {
            fixture in
            // Arrange
            try await fixture.expire(try await fixture.row().access)
            await fixture.observe(.pathUnsatisfied)
            let launched = try await fixture.changeOwner()
            let mark = try await fixture.logMark()

            // Act
            let preparation = await launched.refresher.prepareForRequests()
            let run = try await withThrowingTaskGroup(of: Result<GetTokenOwnerResponse, NetworkFailure>?.self) { group -> OfflineRun in
                group.addTask { await fixture.whoami() }
                await fixture.advanceCoordinator(by: .seconds(10), step: .seconds(1))
                let sentOffline = try await fixture.proxy.log(since: mark).count
                await fixture.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
                await fixture.untilRejected(atLeast: 1)
                await fixture.advanceCoordinator(by: .seconds(6), step: .milliseconds(200))
                return OfflineRun(sentOffline: sentOffline, owner: try await group.next() ?? nil)
            }
            let refreshes = try await fixture.refreshes(since: mark)

            // Assert
            #expect(preparation == .unchanged)
            #expect(run.sentOffline == 0)
            #expect(try run.owner?.get().deviceId == fixture.session.deviceId)
            #expect(refreshes.map(\.status) == [200])
            #expect(try await fixture.row().generation == (try CredentialGeneration(1)))
            #expect(try await fixture.stage() == .active)
        }
    }

    /// When the refresh token expired softly (the access token's first rejection says `soft_logout: true`, the
    /// token endpoint `invalid_grant`), the session ends as `softLoggedOut` with the stored tokens and the device
    /// kept; re-authenticating with OAuth for the same device passes the continuity check (the device's keys are
    /// still listed) and the same device continues (C58, A5).
    @Test func softLogoutTrueKeepsEverything() async throws {
        try await SessionFixture.with(tokens: .shortLived(access: .seconds(3_600), refresh: .seconds(3_600), grace: .seconds(86_400), expiredRefresh: .softLogout)) {
            fixture in
            // Arrange
            let keys = DeviceIdentityKeys(ed25519: "w43EdKey", curve25519: "w43CurveKey")
            _ = try await fixture.coordinator.send(
                UploadKeys(request: UploadKeysRequest(deviceKeys: try Self.deviceKeys(fixture.session, keys))), scope: fixture.scope,
                options: SendOptions(trace: .random()))
            let before = try await fixture.row()
            try await fixture.expire(before.access)
            try await fixture.expireRefreshGrant()

            // Act
            let ended = await fixture.whoami()
            let stageAfterEnd = try await fixture.stage()
            let kept = try await fixture.row()
            guard case .found(let registered) = try await fixture.registry.account(fixture.account) else {
                Issue.record("the registry lost the account")
                return
            }
            let outcome = try await fixture.flows.reauthenticate(
                registered, with: .oauth(fixture.metadata), keys: keys, refresher: try fixture.owner.refresher,
                registry: fixture.registry)
            let resumed = await fixture.whoami()

            // Assert
            #expect(ended.networkFailure == .authentication(.notSignedIn))
            #expect(stageAfterEnd == .softLoggedOut(.refreshTokenExpired))
            #expect(kept.access == before.access)
            #expect(kept.refresh == before.refresh)
            #expect(kept.generation == before.generation)
            #expect(outcome == .resumed(try before.generation.next()))
            #expect(try resumed.get().deviceId == fixture.session.deviceId)
            #expect(try await fixture.stage() == .active)
        }
    }

    /// Sign In Again whose device check fails once (audits once-and-order-4 A-4): the soft-logged-out account signs in
    /// again with OAuth for its own device, and the proxy answers the first `/keys/query` of the continuity check with 502.
    /// The check goes again 2 s later on the executor's clock, passes, and the same device continues; nothing was logged
    /// out or revoked, and tuwunel still lists the device with the keys it uploaded before.
    @Test func signInAgainWhoseDeviceCheckFailsOnceKeepsTheDeviceAndItsKeys() async throws {
        try await SessionFixture.with(tokens: .shortLived(access: .seconds(3_600), refresh: .seconds(3_600), grace: .seconds(86_400), expiredRefresh: .softLogout)) {
            fixture in
            // Arrange
            let keys = DeviceIdentityKeys(ed25519: "a4EdKey", curve25519: "a4CurveKey")
            _ = try await fixture.coordinator.send(
                UploadKeys(request: UploadKeysRequest(deviceKeys: try Self.deviceKeys(fixture.session, keys))), scope: fixture.scope,
                options: SendOptions(trace: .random()))
            let before = try await fixture.row()
            try await fixture.expire(before.access)
            try await fixture.expireRefreshGrant()
            _ = await fixture.whoami()
            guard case .found(let registered) = try await fixture.registry.account(fixture.account) else {
                Issue.record("the registry lost the account")
                return
            }
            let pauses = ManualTimeSource()
            let flows = SignInFlows(
                sender: fixture.coordinator, authenticator: fixture.browser, channel: .tests, estimate: ServerClockEstimate(time: pauses.timeSource),
                time: pauses.timeSource, jitter: .none)
            let refresher = try fixture.owner.refresher
            let mark = try await fixture.proxy.logMark()
            _ = try await fixture.proxy.addRule(
                .exactPath("/_matrix/client/v3/keys/query", method: .post),
                .replace(ReplacementResponse(status: 502, body: .text("<html>Bad Gateway</html>"), contentType: "text/html"), forward: .never), times: 1)

            // Act
            let work = Task { () async -> Result<ReauthOutcome, ReauthFailure> in
                do throws(ReauthFailure) {
                    return .success(
                        try await flows.reauthenticate(registered, with: .oauth(fixture.metadata), keys: keys, refresher: refresher, registry: fixture.registry))
                } catch {
                    return .failure(error)
                }
            }
            let driver = Task { () async -> Duration? in
                guard await pauses.continuous.sleepers(atLeast: 1) == .reached, let next = pauses.continuous.nextDeadline else {
                    return nil
                }
                await pauses.advance(by: next.after)
                return next.after
            }
            let outcome = await work.value
            driver.cancel()
            let pause = await driver.value
            let log = try await fixture.proxy.log(since: mark)
            let resumed = await fixture.whoami()
            let token = try await fixture.row().access
            let listed = try await HarnessHTTP(baseURL: fixture.server.serverURL).send(
                RawAdminRequest(
                    method: .post, path: "/_matrix/client/v3/keys/query",
                    body: ["device_keys": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(fixture.session.userId.rawValue), value: [])]))]),
                bearer: token.revealForAuthorizationHeader()
            ).requiring(status: 200..<300, path: "keys/query").document().root
            let device = fixture.session.deviceId.rawValue
            let deviceKeys = try listed.member("device_keys").member(JSONKey(fixture.session.userId.rawValue)).member(JSONKey(device)).member("keys")

            // Assert
            #expect(outcome == .success(.resumed(try before.generation.next())))
            #expect(pause == .seconds(2))
            #expect(log.filter { $0.method == "POST" && $0.path == "/_matrix/client/v3/keys/query" }.map(\.status) == [502, 200])
            #expect(log.filter { $0.path.hasSuffix("/logout") || $0.path.contains("revoke") }.isEmpty)
            #expect(try resumed.get().deviceId == fixture.session.deviceId)
            #expect(try deviceKeys.decode(String.self, at: JSONKey("ed25519:\(device)")) == keys.ed25519)
            #expect(try deviceKeys.decode(String.self, at: JSONKey("curve25519:\(device)")) == keys.curve25519)
            #expect(try await fixture.stage() == .active)
        }
    }

    /// A poll loop through the coordinator (the sync engine's role until W6.1) keeps its position across an access
    /// token the server stops accepting: every message the other user sent arrives exactly once and in order (C48).
    /// Weaker oracle for the engine itself: the loop is the test's own; tuwunel decides the order.
    @Test
    func tokenExpiryDuringSyncResumesWithoutLossOrDuplicate() async throws {
        try await SessionFixture.with(tokens: .shortLived(access: .seconds(3_600), refresh: .seconds(3_600), grace: .seconds(86_400), expiredRefresh: .softLogout)) {
            fixture in
            // Arrange
            let bob = try await fixture.server.registerUser(prefix: "bob")
            let room = try await Self.sharedRoom(fixture, with: bob)
            var since = try await Self.position(fixture)
            let mark = try await fixture.logMark()

            // Act
            var sent: [String] = []
            var received: [String] = []
            for index in 0..<6 {
                if index == 3 {
                    try await fixture.expire(try await fixture.row().access)
                }
                sent.append(try await Self.send("message \(index)", to: room, as: bob, fixture))
                let poll = try await Self.poll(fixture, since: since, until: sent.count - received.count, in: room)
                since = poll.since
                received += poll.events
            }
            let refreshes = try await fixture.refreshes(since: mark)

            // Assert
            #expect(received == sent)
            #expect(Set(received).count == received.count)
            #expect(refreshes.count >= 1)
            #expect(refreshes.allSatisfy { $0.status == 200 })
            #expect(try await fixture.stage() == .active)
        }
    }

    /// The refresh's first step after a rejection, as the coordinator's clock shows it: the refresh task's wait at the
    /// stable-path gate (`refresh.run.deadline`), or the deadline watch of an exchange (`net.exchange.deadlines`) when
    /// the refresh went out without waiting. Read now and again whenever a sleeper registers on the clock, so nothing
    /// polls; no sleeper of the clock ends meanwhile, because the clock does not move and the rejected request's own
    /// deadline watch ended with its answer.
    private static func refreshStep(on clocks: TestTimeSource) async -> RefreshStep {
        while true {
            let count = clocks.continuous.sleeperCount
            let labels = clocks.continuous.sleepers.compactMap(\.label)
            if labels.contains("refresh.run.deadline") {
                return .heldForStablePath
            }
            if labels.contains("net.exchange.deadlines") {
                return .sent
            }
            _ = await PendingWaits.shared.awaiting("the refresh waits at the stable-path gate or goes out") {
                await clocks.continuous.sleepers(atLeast: count + 1)
            }
        }
    }

    /// The `device_keys` object of the session's device with `keys`.
    private static func deviceKeys(_ session: SignedInSession, _ keys: DeviceIdentityKeys) throws -> DeviceKeysObject {
        let device = session.deviceId.rawValue
        return DeviceKeysObject(
            userId: session.userId, deviceId: session.deviceId, algorithms: [],
            keys: KeyMap(entries: [
                KeyMapEntry(id: KeyID(algorithm: .ed25519, identifier: device), value: keys.ed25519),
                KeyMapEntry(id: KeyID(algorithm: .curve25519, identifier: device), value: keys.curve25519),
            ]),
            signatures: Signatures(signers: [
                SignaturesBySigner(
                    userId: session.userId,
                    signatures: KeyMap(entries: [KeyMapEntry(id: KeyID(algorithm: .ed25519, identifier: device), value: "w43Signature")]))
            ]))
    }

    /// A room bob created and the account joined through the coordinator.
    private static func sharedRoom(_ fixture: SessionFixture, with bob: TestAccount) async throws -> RoomId {
        let created = try await fixture.server.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["preset": "public_chat"]), as: bob
        ).requiring(status: 200..<300, path: "createRoom")
        let room = try RoomId(try created.document().root.decode(String.self, at: "room_id"))
        _ = try await fixture.coordinator.send(JoinRoomById(roomId: room), scope: fixture.scope, options: SendOptions(trace: .random()))
        return room
    }

    /// The position after an initial sync through the coordinator.
    private static func position(_ fixture: SessionFixture) async throws -> String {
        let received = try await fixture.coordinator.send(
            Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: SendOptions(trace: .random()))
        return try nextBatch(of: received.value).rawValue
    }

    /// Sends `text` as bob and returns the event ID.
    private static func send(_ text: String, to room: RoomId, as bob: TestAccount, _ fixture: SessionFixture) async throws -> String {
        try await fixture.server.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/send/m.room.message/\(UUID().uuidString)",
                body: ["msgtype": "m.text", "body": .string(text)]),
            as: bob
        ).requiring(status: 200..<300, path: "send").document().root.decode(String.self, at: "event_id")
    }

    /// Long-polls from `since` until `expected` new timeline events of `room` arrived, returning them and the position
    /// after them. Each request asks the server to wait 30 s; the listener's virtual long poll answers it as soon as the
    /// server has news, so the loop goes round once per answer and never on a timer.
    private static func poll(_ fixture: SessionFixture, since: String, until expected: Int, in room: RoomId) async throws -> PollRun {
        var position = since
        var events: [String] = []
        while events.count < expected {
            let received = try await fixture.coordinator.send(
                Sync(since: try SyncToken(position), serverTimeout: Self.longPoll, profile: .longPoll(serverTimeout: Self.longPoll, attempt: 0)),
                scope: fixture.scope, options: SendOptions(trace: .random()))
            guard case .memory(let bytes) = received.value.body else {
                throw PollError.spilled
            }
            let root = try JSONDocument.parse(bytes).root
            position = try root.decode(String.self, at: "next_batch")
            let timeline = root["rooms"]?["join"]?[JSONKey(room.rawValue)]?["timeline"]?["events"]
            events += (try timeline?.decode([JSONObject].self) ?? []).compactMap {
                guard case .string(let type)? = $0["type"], type == "m.room.message", case .string(let id)? = $0["event_id"] else {
                    return nil
                }
                return id
            }
        }
        return PollRun(events: events, since: position)
    }

    /// How long each poll asks the server to wait.
    private static let longPoll: Duration = .seconds(30)
}

/// Why the sync stand-in could not read an answer.
private enum PollError: Error {
    /// The answer went to a file instead of memory.
    case spilled
}

/// What the wake test saw.
private struct WakeRun: Sendable {
    /// The refresh's first step after the rejection.
    let step: RefreshStep
    /// Refresh requests the proxy logged before 5 s of stable path.
    let refreshesBeforeHold: Int
    /// The rejected request's final outcome.
    let owner: Result<GetTokenOwnerResponse, NetworkFailure>?
}

/// Where a refresh went first after a rejection.
private enum RefreshStep: Sendable, Equatable {
    /// It waits at the coordinator's stable-path gate.
    case heldForStablePath
    /// It went out on the wire.
    case sent
}

/// What the known-expiry test saw.
private struct WakePreparation: Sendable {
    /// What the owner's preparation did.
    let preparation: RefreshPreparation?
    /// Requests the proxy saw before 5 s of stable path.
    let requestsBeforeHold: Int
}

/// What the offline launch saw.
private struct OfflineRun: Sendable {
    /// Requests the proxy saw while the path was unsatisfied.
    let sentOffline: Int
    /// The request's final outcome.
    let owner: Result<GetTokenOwnerResponse, NetworkFailure>?
}

/// One poll run of the sync stand-in.
private struct PollRun: Sendable {
    /// The new message event IDs, in order.
    let events: [String]
    /// The position after them.
    let since: String
}

/// Test conveniences over outcomes.
extension RefreshOutcome {
    /// The failure class of a transient outcome, `nil` otherwise.
    fileprivate var failureClass: FailureClass? {
        guard case .retryLater(let failure) = self else {
            return nil
        }
        return failure.failureClass
    }
}
