import Foundation
import Testing

import FabricJSON
import FabricTestHarness

/// Acceptance tests of the proxy's counters and delays.
struct FaultProxyTimingTests {
    /// Three continuations of one token and one of another are held on the virtual clock; the counters show
    /// three and one in flight, and the initial sync that carried no `since` is counted apart.
    @Test func proxyCountsConcurrentSinceSyncsPerToken() async throws {
        try await ProxyFixture.with(clock: .virtual) { fixture in
            // Arrange
            let bob = try await fixture.instance.registerUser(prefix: "bob")
            let aliceStart = try await fixture.direct.send(fixture.syncRequest(), bearer: fixture.alice.accessToken)
            let bobStart = try await fixture.direct.send(fixture.syncRequest(), bearer: bob.accessToken)
            let aliceSince = try fixture.nextBatch(of: aliceStart)
            let bobSince = try fixture.nextBatch(of: bobStart)
            try await fixture.proxy.addRule(
                ProxyMatch(path: "/sync$", since: .present), .delay(.seconds(60), at: .firstByte))
            let alice = fixture.alice.accessToken

            // Act
            async let first = fixture.viaProxy.send(fixture.syncRequest(since: aliceSince), bearer: alice)
            async let second = fixture.viaProxy.send(fixture.syncRequest(since: aliceSince), bearer: alice)
            async let third = fixture.viaProxy.send(fixture.syncRequest(since: aliceSince), bearer: alice)
            async let bobs = fixture.viaProxy.send(fixture.syncRequest(since: bobSince), bearer: bob.accessToken)
            let initial = try await fixture.viaProxy.send(fixture.syncRequest(), bearer: alice)
            try await eventually("all four continuations to be held") {
                try await fixture.proxy.pending().waitingMilliseconds.count == 4
            }
            let during = try await fixture.proxy.counters()
            try await fixture.proxy.advanceClock(by: .seconds(60))
            let statuses = try await [first.status, second.status, third.status, bobs.status]
            let after = try await fixture.proxy.counters()

            // Assert
            #expect(initial.status == 200)
            #expect(statuses == [200, 200, 200, 200])
            #expect(during.sync(token: alice, since: .present)?.inFlight == 3)
            #expect(during.sync(token: bob.accessToken, since: .present)?.inFlight == 1)
            #expect(during.sync(token: alice, since: .absent)?.inFlight == 0)
            #expect(during.sync(token: alice, since: .absent)?.total == 1)
            #expect(after.sync(token: alice, since: .present)?.inFlight == 0)
            #expect(after.sync(token: alice, since: .present)?.maxInFlight == 3)
            #expect(after.sync(token: alice, since: .present)?.total == 3)
            #expect(after.sync(token: bob.accessToken, since: .present)?.maxInFlight == 1)
        }
    }

    /// The first byte of the answer is withheld for 90 virtual seconds: nothing arrives after 89, the answer
    /// arrives with the 90th, and the whole test takes a fraction of a real second.
    @Test func proxyDelaysFirstByteBy90Seconds() async throws {
        try await ProxyFixture.with(clock: .virtual) { fixture in
            // Arrange
            let path = "/_matrix/client/versions"
            try await fixture.proxy.addRule(.exactPath(path), .delay(.seconds(90), at: .firstByte))
            let answered = Flag()
            let clock = ContinuousClock()
            let begin = clock.now

            // Act
            async let response: RawJSONResponse = {
                let response = try await fixture.viaProxy.send(RawAdminRequest(method: .get, path: path))
                answered.raise()
                return response
            }()
            try await eventually("the answer to be held for 90 s") {
                try await fixture.proxy.pending().waitingMilliseconds == [90_000]
            }
            try await fixture.proxy.advanceClock(by: .seconds(89))
            let remaining = try await fixture.proxy.pending().waitingMilliseconds
            let answeredAt89 = answered.isRaised
            try await fixture.proxy.advanceClock(by: .seconds(1))
            let versions = try await response
            let elapsed = clock.now - begin

            // Assert
            #expect(remaining == [1000])
            #expect(answeredAt89 == false)
            #expect(versions.status == 200)
            #expect(try versions.document().root.member("versions").elements().isEmpty == false)
            #expect(elapsed < .seconds(30))
        }
    }

    /// On the real clock a first-byte delay of 400 ms really holds the answer for that long.
    @Test func realClockFirstByteDelayHoldsTheAnswerForItsDuration() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let path = "/_matrix/client/versions"
            let request = RawAdminRequest(method: .get, path: path)
            let clock = ContinuousClock()
            try await fixture.proxy.addRule(.exactPath(path), .delay(.milliseconds(400), at: .firstByte), times: 1)

            // Act
            let begin = clock.now
            let delayed = try await fixture.viaProxy.send(request)
            let delayedFor = clock.now - begin
            let prompt = try await fixture.viaProxy.send(request)
            let promptlyFor = clock.now - begin - delayedFor

            // Assert
            #expect(delayed.status == 200)
            #expect(delayedFor >= .milliseconds(400))
            #expect(prompt.status == 200)
            #expect(promptlyFor < .milliseconds(400))
        }
    }

    /// Counts keyed by operation collapse identifiers, so two sends to different rooms count as one operation.
    @Test func proxyCountsRequestsPerPathAndPerOperation() async throws {
        try await ProxyFixture.with { fixture in
            // Arrange
            let roomOne = try await fixture.createRoom(name: "one")
            let roomTwo = try await fixture.createRoom(name: "two")
            func send(_ room: String) async throws -> RawJSONResponse {
                try await fixture.viaProxy.send(
                    RawAdminRequest(
                        method: .put, path: "/_matrix/client/v3/rooms/\(room)/send/m.room.message/\(UUID().uuidString)",
                        body: ["msgtype": "m.text", "body": "hi"]),
                    bearer: fixture.alice.accessToken)
            }

            // Act
            let first = try await send(roomOne)
            let second = try await send(roomTwo)
            let counters = try await fixture.proxy.counters()

            // Assert
            #expect(first.status == 200 && second.status == 200)
            #expect(counters.operations["PUT /_matrix/client/v3/rooms/{id}/send/{type}/{txn}"] == 2)
            #expect(counters.requests.filter { $0.key.hasPrefix("PUT ") }.count == 2)
        }
    }
}
