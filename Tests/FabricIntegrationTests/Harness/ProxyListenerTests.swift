import FabricCore
import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

import FabricTestHarness

/// Self-tests of the multiplexed fault proxy (ES 1.13.3) on an in-process `CannedUpstream`: the listeners of one host
/// keep their rules, counters and credentials apart, waits run on the listener's virtual clock, the listener reports
/// its open, parked, abandoned and received requests, and stopping cancels what is in flight at once. No real-time wait: every wait is a
/// proxy answer to `await_pending`, `await_parked` or `await_finished`, or a client's own answer. Only the tenant test
/// uses tuwunel (a farm server), since the tokens it guards are the ones the tenant's registrations issue.
@Suite(.scratchDirectory) struct ProxyListenerTests {
    /// A held request is open and parked while it waits for its release; once released and written back, the listener
    /// reports nothing open and the log shows the forwarded answer, finished.
    @Test func heldRequestIsOpenAndParkedUntilReleasedAndWrittenBack() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            try await fixture.proxy.addRule(.exactPath(ListenerFixture.versionsPath), .hold(name: "held", until: .release))
            async let answer = fixture.client.send(ListenerFixture.versions)
            let held = try await fixture.proxy.awaitPending(.holdsNamed("held"), .atLeast(1))

            // Act
            let released = try await fixture.proxy.release(name: "held")
            let response = try await answer
            let written = try await fixture.proxy.awaitParked(.everyOpenRequest)
            let log = try await fixture.proxy.finishedLog()

            // Assert
            #expect(held.inFlight == 1)
            #expect(held.parked == 1)
            #expect(released == 1)
            #expect(response.status == 200)
            #expect(written.inFlight == 0)
            #expect(written.parked == 0)
            #expect(log.map(\.status) == [200])
            #expect(log.map(\.progress) == [.finished])
            #expect(fixture.upstream.requests.map(\.path) == [ListenerFixture.versionsPath])
        }
    }

    /// A body throttled to 50 bytes a second is written in steps due every 100 ms from the body's start, so one
    /// advance of two seconds releases all twenty steps: the listener writes the whole body and nothing stays open or
    /// parked.
    @Test func oneAdvanceReleasesEveryThrottleStepThatCameDue() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            let body = Array(repeating: UInt8(ascii: "x"), count: 100)
            fixture.upstream.add(CannedRoute(method: .get, path: "/media", response: CannedResponse(status: 200, body: body)))
            try await fixture.proxy.addRule(.exactPath("/media"), .throttle(bytesPerSecond: 50))
            async let _ = fixture.client.send(RawAdminRequest(method: .get, path: "/media"))
            let throttled = try await fixture.proxy.awaitParked(.exactly(1))

            // Act
            try await fixture.proxy.advanceClock(by: .seconds(2))
            let settled = try await fixture.proxy.awaitParked(.everyOpenRequest)
            let log = try await fixture.proxy.log()

            // Assert
            #expect(throttled.nextDeadline == .milliseconds(100))
            #expect(settled.inFlight == 0)
            #expect(settled.waitingMilliseconds.isEmpty)
            #expect(log.map(\.bytesOut) == [100])
            #expect(log.map(\.progress) == [.finished])
            #expect(log.map(\.status) == [200])
        }
    }

    /// A hold until the server answers asks the server once, then waits its 100 ms interval on the listener's clock:
    /// without an advance it asks no more, and the advance after the server changed makes it ask again and answer.
    @Test func holdUntilTheServerAnswersAsksAgainOnlyWhenTheListenerClockPassesItsInterval() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            try await fixture.proxy.addRule(
                .exactPath(ListenerFixture.versionsPath), .hold(name: "state", until: .serverAnswers(path: "/state", token: nil)))
            async let _ = fixture.client.send(ListenerFixture.versions)
            let waiting = try await fixture.proxy.awaitPending(.waiting, .atLeast(1))
            let asksBeforeAdvance = fixture.upstream.requests.filter { $0.path == "/state" }.count
            fixture.upstream.add(CannedRoute(method: .get, path: "/state", response: .json(["ready": true])))

            // Act
            try await fixture.proxy.advanceClock(by: .milliseconds(100))
            let settled = try await fixture.proxy.awaitParked(.everyOpenRequest)
            let log = try await fixture.proxy.log()

            // Assert
            #expect(waiting.nextDeadline == .milliseconds(100))
            #expect(waiting.parked == 1)
            #expect(asksBeforeAdvance == 1)
            #expect(fixture.upstream.requests.filter { $0.path == "/state" }.count == 2)
            #expect(settled.inFlight == 0)
            #expect(log.map(\.status) == [200])
        }
    }

    /// Stopping a host while one of its listeners black-holes a request cancels that request and closes its
    /// connection: the client fails at once instead of waiting, and the host exits by itself, no kill needed.
    @Test func stoppingAHostWithARequestInFlightCancelsItAndExitsByItself() async throws {
        // Arrange
        let upstream = try await CannedUpstream.start(routes: [ListenerFixture.versionsRoute])
        let host = try await ProxyHost.launch()
        let proxy = try await host.open(upstream: upstream.url, clock: .virtual)
        try await proxy.addRule(.any, .blackHole)
        async let answer = HarnessHTTP(baseURL: proxy.url).send(ListenerFixture.versions)
        let swallowed = try await proxy.awaitPending(.blackHoles, .atLeast(1))

        // Act
        let stop = try await host.stop()
        let outcome: ClientOutcome
        do {
            outcome = .answered(try await answer.status)
        } catch {
            outcome = .failed
        }
        upstream.stop()

        // Assert
        #expect(swallowed.parked == 1)
        #expect(stop.cancelledRequests == 1)
        #expect(stop.exit == .exited(0))
        #expect(outcome == .failed)
        #expect(upstream.requests.isEmpty)
    }

    /// Closing one listener cancels its held request and leaves the other listener of the same host serving.
    @Test func closingOneListenerCancelsItsHeldRequestAndLeavesTheOtherServing() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            let other = try await fixture.proxy.host.open(upstream: fixture.upstream.url, clock: .virtual)
            try await fixture.proxy.addRule(.any, .hold(name: "closing", until: .release))
            async let answer = fixture.client.send(ListenerFixture.versions)
            _ = try await fixture.proxy.awaitPending(.holdsNamed("closing"), .atLeast(1))

            // Act
            let cancelled = try await fixture.proxy.close()
            let outcome: ClientOutcome
            do {
                outcome = .answered(try await answer.status)
            } catch {
                outcome = .failed
            }
            let otherResponse = try await HarnessHTTP(baseURL: other.url).send(ListenerFixture.versions)
            await other.stop()

            // Assert
            #expect(cancelled == 1)
            #expect(outcome == .failed)
            #expect(otherResponse.status == 200)
        }
    }

    /// Two listeners of one host in front of one upstream keep their own rules and counters: the rule of the first
    /// answers its request without forwarding it, while the second forwards its own.
    @Test func listenersOfOneHostKeepTheirOwnRulesAndCounters() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            let other = try await fixture.proxy.host.open(upstream: fixture.upstream.url, clock: .virtual)
            try await fixture.proxy.addRule(.any, .replace(ReplacementResponse(status: 503, body: .text("down")), forward: .never))

            // Act
            let replaced = try await fixture.client.send(ListenerFixture.versions)
            let forwarded = try await HarnessHTTP(baseURL: other.url).send(ListenerFixture.versions)
            let firstCounters = try await fixture.proxy.counters()
            let otherCounters = try await other.counters()
            await other.stop()

            // Assert
            #expect(replaced.status == 503)
            #expect(forwarded.status == 200)
            #expect(firstCounters.requests == ["GET \(ListenerFixture.versionsPath)": 1])
            #expect(otherCounters.requests == ["GET \(ListenerFixture.versionsPath)": 1])
            #expect(fixture.upstream.requests.count == 1)
        }
    }

    /// A tenant's listener answers a request carrying another tenant's token with 500 and counts it, without
    /// forwarding it, and forwards the tenant's own token.
    @Test func tenantListenerRefusesAnotherTenantsTokenAndCountsIt() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            let host = fixture.proxy.host
            let mine = try await host.open(
                upstream: fixture.upstream.url, clock: .virtual, owner: .tenant(tag: "mine-tenant", tokens: ["token-mine"]))
            try await host.claim(tokens: ["token-theirs"], forTenant: "their-tenant")
            let client = HarnessHTTP(baseURL: mine.url)

            // Act
            let foreign = try await client.send(ListenerFixture.versions, bearer: "token-theirs")
            let own = try await client.send(ListenerFixture.versions, bearer: "token-mine")
            let counters = try await mine.counters()
            await mine.stop()

            // Assert
            #expect(foreign.status == 500)
            #expect(own.status == 200)
            #expect(counters.foreignToken == 1)
            #expect(fixture.upstream.requests.map { $0.headers["authorization"] } == ["Bearer token-mine"])
        }
    }

    /// The token a login, registration or refresh answer through one tenant's listener issues is claimed for that
    /// tenant: the listener of another tenant then refuses it with 500 and counts it, while the issuing tenant's
    /// listener keeps forwarding it.
    @Test(arguments: [
        "/_matrix/client/v3/login", "/_matrix/client/v3/register", "/_matrix/client/v3/refresh", "/_matrix/client/r0/login",
    ])
    func tenantListenerLearnsTheTokenAnIssuingAnswerThroughItCarries(issuingPath: String) async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            let issued = "token-issued-at\(issuingPath.replacingOccurrences(of: "/", with: "-"))"
            fixture.upstream.add(
                CannedRoute(method: .post, path: issuingPath, response: .json(["access_token": .string(issued), "device_id": "D"])))
            let host = fixture.proxy.host
            let issuing = try await host.open(
                upstream: fixture.upstream.url, clock: .virtual, owner: .tenant(tag: "issuing\(issuingPath)", tokens: []))
            let other = try await host.open(
                upstream: fixture.upstream.url, clock: .virtual, owner: .tenant(tag: "other\(issuingPath)", tokens: []))
            let issuingClient = HarnessHTTP(baseURL: issuing.url)

            // Act
            let issuance = try await issuingClient.send(RawAdminRequest(method: .post, path: issuingPath, body: [:]))
            let refused = try await HarnessHTTP(baseURL: other.url).send(ListenerFixture.versions, bearer: issued)
            let own = try await issuingClient.send(ListenerFixture.versions, bearer: issued)
            let otherCounters = try await other.counters()
            let issuingCounters = try await issuing.counters()
            await issuing.stop()
            await other.stop()

            // Assert
            #expect(issuance.status == 200)
            #expect(refused.status == 500)
            #expect(own.status == 200)
            #expect(otherCounters.foreignToken == 1)
            #expect(issuingCounters.foreignToken == 0)
            #expect(fixture.upstream.requests.map(\.path) == [issuingPath, ListenerFixture.versionsPath])
            #expect(fixture.upstream.requests.last?.headers["authorization"] == "Bearer \(issued)")
        }
    }

    /// A request naming another authority than the listener's own address, without Fetch metadata, as the probes some
    /// local processes send every new loopback port (`GET /` for `localhost:<port>`), is answered 421 before anything
    /// counts, logs or forwards it and counted apart as a stray: the listener's counters, log and open count and the
    /// upstream's log show only the test's request. The probe asks for a path of its own, so a real probe of `GET /`
    /// arriving meanwhile cannot change its count.
    @Test func listenerAnswersARequestForAnotherAuthorityWithoutCountingLoggingOrForwardingIt() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            let port = try #require(fixture.proxy.url.port)

            // Act
            let stray = await StrayRequest.send(
                path: ListenerFixture.namedProbePath, authority: "localhost:\(port)", to: fixture.proxy.url)
            let own = try await fixture.client.send(ListenerFixture.versions)
            let settled = try await fixture.proxy.awaitParked(.everyOpenRequest)
            let counters = try await fixture.proxy.counters()
            let strays = try await fixture.proxy.strays()
            let log = try await fixture.proxy.log()

            // Assert
            #expect(stray == .answered(status: 421))
            #expect(own.status == 200)
            #expect(settled.inFlight == 0)
            #expect(counters.requests == ["GET \(ListenerFixture.versionsPath)": 1])
            #expect(strays["GET \(ListenerFixture.namedProbePath)"] == 1)
            #expect(log.map(\.path) == [ListenerFixture.versionsPath])
            #expect(fixture.upstream.requests.map(\.path) == [ListenerFixture.versionsPath])
        }
    }

    /// The canned upstream answers a request naming another authority than its own address, without Fetch metadata,
    /// 421 and lists it apart exactly once without logging or routing it, so its log holds only the test's own
    /// request, answered. The stray reaches the upstream on whatever port the kernel gave it, also a former peer port
    /// that Network.framework refuses this process (`LoopbackConnection`; RawLoopbackClientTests prove the transport).
    @Test func cannedUpstreamAnswersAStrayForAnotherAuthority421AndListsItOnce() async throws {
        // Arrange
        let upstream = try await CannedUpstream.start(routes: [ListenerFixture.versionsRoute])
        let port = try #require(upstream.url.port)

        // Act
        let stray = await StrayRequest.send(
            path: ListenerFixture.versionsPath, authority: "localhost:\(port)", to: upstream.url)
        let own = try await HarnessHTTP(baseURL: upstream.url).send(ListenerFixture.versions)
        let logged = upstream.requests
        let strays = upstream.strays
        upstream.stop()

        // Assert
        #expect(stray == .answered(status: 421))
        #expect(own.status == 200)
        #expect(logged.map(\.path) == [ListenerFixture.versionsPath])
        #expect(strays.filter { $0.hasSuffix(ListenerFixture.versionsPath) } == ["GET \(ListenerFixture.versionsPath)"])
    }

    /// Starting the canned upstream is a pending wait of the test that starts it, named for what it waits for, and the
    /// wait is over once the port is bound. The sighting is armed before the start; a wait of the test's own ends it
    /// when the start registered none, so a missing registration fails instead of parking the test.
    @Test func cannedUpstreamStartIsAPendingWaitOfItsTestUntilItListens() async throws {
        // Arrange
        let own = RunningTest.test(id: String(describing: try #require(Test.current).id))
        let activity = Activity.tracked()
        let sighting = activity.root("pending-wait sighting") { await PendingWaits.shared.sighting { $0.test == own } }
        await activity.quiescent()

        // Act
        let upstream = try await CannedUpstream.start(routes: [ListenerFixture.versionsRoute])
        let after = PendingWaits.shared.pending.filter { $0.test == own }
        await PendingWaits.shared.awaiting("no wait began") {}
        let seen = await sighting.value
        upstream.stop()

        // Assert
        #expect(seen.awaits == "the canned upstream to listen on 127.0.0.1")
        #expect(after.isEmpty)
    }

    /// A probe from Node's `fetch` (as one reached a test's listener: `User-Agent: node`, `Sec-Fetch-Mode: cors`) is a
    /// stray even when it names the listener's own address: it is answered 421 and counted apart, while the listener's
    /// counters, log and open count and the upstream's log show only the test's request. The probe asks for a path of
    /// its own, so a real probe of `GET /` arriving meanwhile cannot change its count.
    @Test func listenerAnswersAFetchProbeOfItsOwnAddressWithoutCountingLoggingOrForwardingIt() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            let port = try #require(fixture.proxy.url.port)

            // Act
            let stray = await StrayRequest.send(
                path: ListenerFixture.probePath, authority: "127.0.0.1:\(port)", headers: StrayRequest.nodeFetch, to: fixture.proxy.url)
            let own = try await fixture.client.send(ListenerFixture.versions)
            let settled = try await fixture.proxy.awaitParked(.everyOpenRequest)
            let counters = try await fixture.proxy.counters()
            let strays = try await fixture.proxy.strays()
            let log = try await fixture.proxy.log()

            // Assert
            #expect(stray == .answered(status: 421))
            #expect(own.status == 200)
            #expect(settled.inFlight == 0)
            #expect(counters.requests == ["GET \(ListenerFixture.versionsPath)": 1])
            #expect(strays["GET \(ListenerFixture.probePath)"] == 1)
            #expect(log.map(\.path) == [ListenerFixture.versionsPath])
            #expect(fixture.upstream.requests.map(\.path) == [ListenerFixture.versionsPath])
        }
    }

    /// The canned upstream answers a probe of its own address from Node's `fetch` 421 and lists it apart exactly once,
    /// without logging or routing it, so its log holds only the test's own request, answered. The probe reaches the
    /// upstream on whatever port the kernel gave it, also a former peer port that Network.framework refuses this
    /// process (`LoopbackConnection`; RawLoopbackClientTests prove the transport).
    @Test func cannedUpstreamAnswersAFetchProbeOfItsOwnAddress421AndListsItOnce() async throws {
        // Arrange
        let upstream = try await CannedUpstream.start(routes: [ListenerFixture.versionsRoute])
        let port = try #require(upstream.url.port)

        // Act
        let stray = await StrayRequest.send(
            path: ListenerFixture.probePath, authority: "127.0.0.1:\(port)", headers: StrayRequest.nodeFetch, to: upstream.url)
        let own = try await HarnessHTTP(baseURL: upstream.url).send(ListenerFixture.versions)
        let logged = upstream.requests
        let strays = upstream.strays
        upstream.stop()

        // Assert
        #expect(stray == .answered(status: 421))
        #expect(own.status == 200)
        #expect(logged.map(\.path) == [ListenerFixture.versionsPath])
        #expect(strays.filter { $0.hasSuffix(ListenerFixture.probePath) } == ["GET \(ListenerFixture.probePath)"])
    }

    /// A counter reset clears what the test's requests counted and leaves the stray count, so a test that resets
    /// between its steps still sees every stray its listener refused.
    @Test func strayCountSurvivesACounterReset() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            let port = try #require(fixture.proxy.url.port)
            let stray = await StrayRequest.send(
                path: ListenerFixture.namedProbePath, authority: "localhost:\(port)", to: fixture.proxy.url)
            _ = try await fixture.client.send(ListenerFixture.versions)
            _ = try await fixture.proxy.awaitParked(.everyOpenRequest)
            let before = try await fixture.proxy.strays()

            // Act
            try await fixture.proxy.resetCounters()
            let counters = try await fixture.proxy.counters()
            let after = try await fixture.proxy.strays()

            // Assert
            #expect(stray == .answered(status: 421))
            #expect(before["GET \(ListenerFixture.namedProbePath)"] == 1)
            #expect(counters.requests.isEmpty)
            #expect(after["GET \(ListenerFixture.namedProbePath)"] == 1)
        }
    }

    /// A listener that forwards long polls to a shared server refuses its counters but still answers its stray count,
    /// which no other tenant's activity can change.
    @Test func listenerWhoseCountersAreRefusedStillAnswersItsStrayCount() async throws {
        let reason = "its stray count is answered while its counters are refused, which is under test"
        try await ListenerFixture.with(clock: .virtual, longPoll: .realLongPoll(reason: reason)) { fixture in
            // Arrange
            let port = try #require(fixture.proxy.url.port)
            let stray = await StrayRequest.send(
                path: ListenerFixture.namedProbePath, authority: "localhost:\(port)", to: fixture.proxy.url)

            // Act
            let counted = await CountsOutcome.of(fixture.proxy)
            let strays = try await fixture.proxy.strays()

            // Assert
            #expect(stray == .answered(status: 421))
            #expect(counted == .refused(.syncCountsRefused))
            #expect(strays["GET \(ListenerFixture.namedProbePath)"] == 1)
        }
    }

    /// Two tenants of one farm server each open their listener before registering a user: each registration is
    /// claimed for its tenant, so the first tenant's listener refuses the second tenant's user and forwards its own.
    @Test func tenantListenerRefusesTheUserAnotherTenantRegisteredAfterItOpened() async throws {
        // Arrange
        let mine = try await ServerFarm.shared.tenant()
        let theirs = try await ServerFarm.shared.tenant()
        let proxy = try await mine.proxy(clock: .virtual)
        let theirProxy = try await theirs.proxy(clock: .virtual)
        let alice = try await mine.registerUser(prefix: "alice")
        let bob = try await theirs.registerUser(prefix: "bob")
        let whoami = RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami")
        let client = HarnessHTTP(baseURL: proxy.url)

        // Act
        let foreign = try await client.send(whoami, bearer: bob.accessToken)
        let own = try await client.send(whoami, bearer: alice.accessToken)
        let counters = try await proxy.counters()
        await proxy.stop()
        await theirProxy.stop()

        // Assert
        #expect(foreign.status == 500)
        #expect(own.status == 200)
        #expect(counters.foreignToken == 1)
        #expect(counters.requests == ["GET /_matrix/client/v3/account/whoami": 2])
    }

    /// A request that reaches the listener and finishes leaves its open count as it was and moves its received count by
    /// exactly one, which is how a timeline comparing two readings sees a request that came and went between them.
    @Test func requestThatArrivedAndFinishedMovesTheReceivedCountByOneAndLeavesOpenAsItWas() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            let before = try await fixture.proxy.pending()

            // Act
            let response = try await fixture.client.send(ListenerFixture.versions)
            let after = try await fixture.proxy.awaitParked(.everyOpenRequest)

            // Assert
            #expect(response.status == 200)
            #expect(after.received == before.received + 1)
            #expect(after.inFlight == before.inFlight)
        }
    }

    /// A held request whose client gives up (its task cancelled, which closes the connection) stays open and parked at
    /// the listener, which counts it abandoned until the release ends it; then nothing is open or abandoned.
    @Test func heldRequestWhoseClientClosedItsConnectionCountsAbandonedUntilItEnds() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            try await fixture.proxy.addRule(.exactPath(ListenerFixture.versionsPath), .hold(name: "held", until: .release))
            let client = Task { try await fixture.client.send(ListenerFixture.versions) }
            let held = try await fixture.proxy.awaitPending(.holdsNamed("held"), .atLeast(1))

            // Act
            client.cancel()
            let abandoned = try await fixture.proxy.awaitPending(.abandoned, .exactly(1))
            let released = try await fixture.proxy.release(name: "held")
            let ended = try await fixture.proxy.awaitParked(.everyOpenRequest)
            let outcome: ClientOutcome
            do {
                outcome = .answered(try await client.value.status)
            } catch {
                outcome = .failed
            }

            // Assert
            #expect(held.abandoned == 0)
            #expect(abandoned.inFlight == 1)
            #expect(abandoned.parked == 1)
            #expect(abandoned.abandoned == 1)
            #expect(released == 1)
            #expect(ended.inFlight == 0)
            #expect(ended.abandoned == 0)
            #expect(outcome == .failed)
        }
    }

    /// A frozen listener parks an arriving request before forwarding it, as a stopped server would leave it; the thaw
    /// lets it reach the server and be answered.
    @Test func frozenListenerParksArrivingRequestsUntilTheThaw() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            try await fixture.proxy.freeze()
            async let answer = fixture.client.send(ListenerFixture.versions)
            let frozen = try await fixture.proxy.awaitPending(.open, .atLeast(1))
            let reachedWhileFrozen = fixture.upstream.requests.count

            // Act
            try await fixture.proxy.thaw()
            let response = try await answer
            let thawed = try await fixture.proxy.awaitParked(.everyOpenRequest)

            // Assert
            #expect(frozen.parked == 1)
            #expect(frozen.frozen == .frozen)
            #expect(reachedWhileFrozen == 0)
            #expect(response.status == 200)
            #expect(thawed.frozen == .serving)
            #expect(fixture.upstream.requests.count == 1)
        }
    }

    /// `finishedLog` called while the entry it picks is held waits for that entry to finish: the hold is released
    /// only once the proxy counts the call's `await_finished` as waiting, and the call then answers the entry finished
    /// with the upstream's status and every byte of its body. A `finishedLog` that answered at once, or a proxy that
    /// did not wait, would answer before the release, with the entry still in flight.
    @Test func finishedLogCalledWhileItsEntryIsHeldAnswersOnlyOnceTheEntryFinished() async throws {
        try await ListenerFixture.with(clock: .virtual) { fixture in
            // Arrange
            let body = Array(repeating: UInt8(ascii: "x"), count: 64)
            fixture.upstream.add(CannedRoute(method: .get, path: "/media", response: CannedResponse(status: 200, body: body)))
            try await fixture.proxy.addRule(.exactPath("/media"), .hold(name: "held", until: .release))
            async let answer = fixture.client.send(RawAdminRequest(method: .get, path: "/media"))
            _ = try await fixture.proxy.awaitPending(.holdsNamed("held"), .atLeast(1))

            // Act
            let race = try await withThrowingTaskGroup(of: FinishedLogRace.self) { group in
                group.addTask { .answered(try await fixture.proxy.finishedLog()) }
                group.addTask {
                    _ = try await fixture.proxy.awaitPending(.finishing, .exactly(1))
                    return .proxyWaiting
                }
                let first = try await group.next()
                try await fixture.proxy.release(name: "held")
                switch first {
                case .proxyWaiting:
                    return FinishedLogOrder.answeredAfterTheProxyWaited(try await group.next())
                case .answered, nil:
                    group.cancelAll()
                    return FinishedLogOrder.answeredBeforeTheProxyWaited(first)
                }
            }
            let response = try await answer
            let settled = try await fixture.proxy.awaitParked(.everyOpenRequest)

            // Assert
            let entries: [ProxyLogEntry]? =
                if case .answeredAfterTheProxyWaited(.answered(let entries)) = race { entries } else { nil }
            #expect(entries?.map(\.status) == [200])
            #expect(entries?.map(\.progress) == [.finished])
            #expect(entries?.map(\.bytesOut) == [body.count])
            #expect(response.status == 200)
            #expect(settled.finishing == 0)
            #expect(settled.inFlight == 0)
        }
    }
}

/// What finished first while a `finishedLog` call and a wait for the proxy's `finishing` count ran together.
enum FinishedLogRace: Sendable {
    /// The `finishedLog` call answered these entries.
    case answered([ProxyLogEntry])
    /// The proxy counted the call's `await_finished` as waiting.
    case proxyWaiting
}

/// Whether `finishedLog` answered before or after the proxy counted its wait, with the answer (or what came first).
enum FinishedLogOrder: Sendable {
    /// The proxy counted the wait first; this is what came next.
    case answeredAfterTheProxyWaited(FinishedLogRace?)
    /// `finishedLog` answered (or nothing did) before the proxy counted any wait.
    case answeredBeforeTheProxyWaited(FinishedLogRace?)
}

/// How a client's request through a listener ended.
enum ClientOutcome: Equatable {
    /// It got an answer with this status.
    case answered(Int)
    /// Its connection closed without an answer.
    case failed
}

/// A canned upstream answering `/versions` and a listener of the shared proxy host in front of it, stopped after the
/// test's body whatever it does.
struct ListenerFixture: Sendable {
    /// The path every test asks for.
    static let versionsPath = "/_matrix/client/versions"
    /// The upstream's answer to it.
    static let versionsRoute = CannedRoute(method: .get, path: versionsPath, response: .json(["versions": ["v1.11"]]))
    /// The request for it.
    static let versions = RawAdminRequest(method: .get, path: versionsPath)
    /// The path the self-tests' stray probes from Node's `fetch` ask for, which no real probe does.
    static let probePath = "/fetch-probe-of-a-self-test"
    /// The path the self-tests' stray probes naming another authority ask for, which no real probe does.
    static let namedProbePath = "/named-probe-of-a-self-test"

    /// The upstream.
    let upstream: CannedUpstream
    /// The listener under test.
    let proxy: FaultProxy
    /// A client of the listener.
    let client: HarnessHTTP

    /// Runs `body` with an upstream and a listener on `clock` whose long polls end as `longPoll` says, and stops both
    /// afterwards.
    static func with(
        clock: ProxyClock, longPoll: LongPollMode = .upstream, body: (ListenerFixture) async throws -> Void
    ) async throws {
        let upstream = try await CannedUpstream.start(routes: [versionsRoute])
        let proxy: FaultProxy
        do {
            proxy = try await ProxyHost.shared().open(upstream: upstream.url, clock: clock, longPoll: longPoll)
        } catch {
            upstream.stop()
            throw error
        }
        let fixture = ListenerFixture(upstream: upstream, proxy: proxy, client: HarnessHTTP(baseURL: proxy.url))
        do {
            try await body(fixture)
        } catch {
            await proxy.stop()
            upstream.stop()
            throw error
        }
        await proxy.stop()
        upstream.stop()
    }
}
