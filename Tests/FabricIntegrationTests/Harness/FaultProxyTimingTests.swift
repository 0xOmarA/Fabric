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
