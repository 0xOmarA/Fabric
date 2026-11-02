import Foundation
import Testing

import FabricJSON
import FabricTestHarness

/// Acceptance tests of the proxy's counters and delays (ES 1.13.3) on a `CannedUpstream`. A delay waits on the
/// listener's virtual clock, so "not answered yet" is the proxy's own state (its sleepers and the request's log
/// entry) and the test moves the clock instead of waiting.
struct FaultProxyTimingTests {
    /// Three continuations of one token and one of another are held on the virtual clock; the counters show three and
    /// one in flight, and the initial sync that carried no `since` is counted apart. Once the clock passes the delay
    /// all four are answered and the counters keep the highest concurrency each reached.
    @Test func proxyCountsConcurrentSinceSyncsPerToken() async throws {
        let sync = ProxyFixture.syncBody(room: "!counted:fabric.test", timeline: [ProxyFixture.message(id: "$n", body: "n", timestamp: 1)])
        try await ProxyFixture.with(routes: [ProxyFixture.syncRoute(sync)]) { fixture in
            // Arrange
            let alice = "token-alice"
            let bob = "token-bob"
            try await fixture.proxy.addRule(ProxyMatch(path: "/sync$", since: .present), .delay(.seconds(60), at: .firstByte))

            // Act
            async let first = fixture.viaProxy.send(ProxyFixture.syncRequest(since: "s1"), bearer: alice)
            async let second = fixture.viaProxy.send(ProxyFixture.syncRequest(since: "s1"), bearer: alice)
            async let third = fixture.viaProxy.send(ProxyFixture.syncRequest(since: "s1"), bearer: alice)
            async let bobs = fixture.viaProxy.send(ProxyFixture.syncRequest(since: "s1"), bearer: bob)
            let initial = try await fixture.viaProxy.send(ProxyFixture.syncRequest(), bearer: alice)
            let held = try await fixture.proxy.awaitPending(.waiting, .exactly(4))
            let during = try await fixture.proxy.counters()
            try await fixture.proxy.advanceClock(by: .seconds(60))
            let statuses = try await [first.status, second.status, third.status, bobs.status]
            let after = try await fixture.proxy.counters()

            // Assert
            #expect(initial.status == 200)
            #expect(held.waitingMilliseconds == Array(repeating: 60_000, count: 4))
            #expect(statuses == [200, 200, 200, 200])
            #expect(during.sync(token: alice, since: .present)?.inFlight == 3)
            #expect(during.sync(token: bob, since: .present)?.inFlight == 1)
            #expect(during.sync(token: alice, since: .absent)?.inFlight == 0)
            #expect(during.sync(token: alice, since: .absent)?.total == 1)
            #expect(after.sync(token: alice, since: .present)?.inFlight == 0)
            #expect(after.sync(token: alice, since: .present)?.maxInFlight == 3)
            #expect(after.sync(token: alice, since: .present)?.total == 3)
            #expect(after.sync(token: bob, since: .present)?.maxInFlight == 1)
            #expect(after.sync(token: bob, since: .present)?.total == 1)
        }
    }

    /// Counts keyed by operation collapse identifiers, so two sends to different rooms count as one operation and two
    /// paths.
    @Test func proxyCountsRequestsPerPathAndPerOperation() async throws {
        let paths = ["!one:fabric.test", "!two:fabric.test"].map { "/_matrix/client/v3/rooms/\($0)/send/m.room.message/txn-\($0.dropFirst().prefix(3))" }
        let routes = paths.map { CannedRoute(method: .put, path: $0, response: .json(["event_id": "$sent"])) }
        try await ProxyFixture.with(routes: routes) { fixture in
            // Arrange
            let sends = paths.map { RawAdminRequest(method: .put, path: $0, body: ["msgtype": "m.text", "body": "hi"]) }

            // Act
            let first = try await fixture.viaProxy.send(sends[0], bearer: "token-counted")
            let second = try await fixture.viaProxy.send(sends[1], bearer: "token-counted")
            let counters = try await fixture.proxy.counters()

            // Assert
            #expect(first.status == 200)
            #expect(second.status == 200)
            #expect(counters.operations["PUT /_matrix/client/v3/rooms/{id}/send/{type}/{txn}"] == 2)
            #expect(Set(counters.requests.filter { $0.key.hasPrefix("PUT ") }.keys) == Set(paths.map { "PUT \($0)" }))
        }
    }

    /// The first byte of the answer is withheld for 90 seconds of the listener's clock: after 89 the request still
    /// waits its last second with nothing written, and the 90th second answers it with the upstream's body.
    @Test func firstByteDelayOfNinetySecondsAnswersOnlyOnceTheClockPassedIt() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            try await fixture.proxy.addRule(.exactPath(ProxyFixture.versionsPath), .delay(.seconds(90), at: .firstByte))
            async let response = fixture.viaProxy.send(ProxyFixture.versions)
            let delayed = try await fixture.proxy.awaitPending(.waiting, .exactly(1))

            // Act
            try await fixture.proxy.advanceClock(by: .seconds(89))
            let atEightyNine = try await fixture.proxy.awaitParked(.everyOpenRequest)
            let logAtEightyNine = try await fixture.proxy.log()
            try await fixture.proxy.advanceClock(by: .seconds(1))
            let versions = try await response
            let finished = try await fixture.proxy.finishedLog()

            // Assert
            #expect(delayed.waitingMilliseconds == [90_000])
            #expect(atEightyNine.waitingMilliseconds == [1000])
            #expect(logAtEightyNine.map(\.status) == [nil])
            #expect(logAtEightyNine.map(\.bytesOut) == [0])
            #expect(logAtEightyNine.map(\.progress) == [.inFlight])
            #expect(versions.status == 200)
            #expect(versions.body == Data(ProxyFixture.versionsBody.encoded()))
            #expect(finished.map(\.status) == [200])
        }
    }

    /// A listener opened on the real clock reports that clock and refuses to be advanced, so a delay there waits real
    /// time (asyncio's sleep, `clock.py`) and never a test's advance; the virtual listener of the same host accepts
    /// the advance.
    @Test func realClockListenerReportsItsClockAndRefusesAnAdvance() async throws {
        // Arrange
        let upstream = try await CannedUpstream.start(routes: [ProxyFixture.versionsRoute])
        defer { upstream.stop() }
        let real = try await FaultProxy.start(upstream: upstream.url, clock: .real)
        let virtual = try await FaultProxy.start(upstream: upstream.url, clock: .virtual)

        // Act
        let failure = await #expect(throws: HarnessFailure.self) { try await real.advanceClock(by: .seconds(1)) }
        try await virtual.advanceClock(by: .seconds(1))
        await real.stop()
        await virtual.stop()

        // Assert
        #expect(real.clock == .real)
        #expect(virtual.clock == .virtual)
        guard case .counterpart(let counterpart) = failure else {
            Issue.record("expected the proxy's refusal, got \(String(describing: failure))")
            return
        }
        #expect(counterpart.message.contains("real clock cannot be advanced"))
    }
}
