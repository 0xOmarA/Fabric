import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import Foundation
import Testing

/// Admission against a scripted wire and a manual clock (weaker oracle: coordinator internals are checked
/// with a fake transport, and confirmed end to end by the proxy counters of the integration suite, ES 4.2).
struct AdmissionTests {
    /// A 429 on `joinRoom` pauses joins until `Retry-After` while a message of the same rate class goes out
    /// at once (BB-A16 unit variant, attack R2-PERFORMANCE-13).
    @Test func rateLimitPausesOnlyTheLimitedOperation() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let room = try RoomId("!room:fabric.test")
        let messageType = try EventType("m.room.message")
        let firstJoin = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.send(JoinRoomById(roomId: room), scope: fixture.scope, options: fixture.options())
        }
        await fixture.transport.next().respond(status: 429, headers: ["Retry-After": "30"], body: #"{"errcode":"M_LIMIT_EXCEEDED"}"#)
        let rejected = await firstJoin.value

        // Act
        let secondJoin = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.send(JoinRoomById(roomId: room), scope: fixture.scope, options: fixture.options())
        }
        await fixture.settle()
        let message = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.send(
                SendMessage(roomId: room, eventType: messageType, txnId: TransactionId.generate(), content: JSONObject()),
                scope: fixture.scope, options: fixture.options())
        }
        let sentFirst = await fixture.transport.next()
        sentFirst.respond(status: 200, body: #"{"event_id":"$sent"}"#)
        _ = await message.value
        await fixture.advance(by: .seconds(30) - .nanoseconds(1))
        let beforePauseEnds = fixture.transport.requests.count
        await fixture.advance(by: .nanoseconds(1))
        let sentAfterPause = await fixture.transport.next()
        sentAfterPause.respond(status: 200, body: #"{"room_id":"!room:fabric.test"}"#)
        let joined = await secondJoin.value

        // Assert
        #expect(rejected.failure == .rateLimited(retryAfter: .seconds(30)))
        #expect(sentFirst.request.url.path().contains("/send/m.room.message/"))
        #expect(beforePauseEnds == 2)
        #expect(sentAfterPause.request.url.path().hasSuffix("/join"))
        #expect(joined.failure == nil)
    }

    /// A read that waits out rate limits (a people search as the person types) answered 429 with `Retry-After: 12` is
    /// not sent again before twelve seconds, then goes again by itself and returns the server's answer, never the 429;
    /// a 403 after that is returned as it is.
    @Test func readThatWaitsOutRateLimitsGoesAgainAfterTheDelayAndReturnsOtherFailures() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let options = ReadOptions(base: fixture.options(), retry: .waitOutRateLimits)
        let search = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.read(
                SearchUserDirectory(request: SearchUserDirectoryRequest(searchTerm: "ali", limit: 10)), scope: fixture.scope, options: options)
        }
        await fixture.transport.next().respond(status: 429, headers: ["Retry-After": "12"], body: #"{"errcode":"M_LIMIT_EXCEEDED"}"#)

        // Act
        await fixture.advance(by: .seconds(12) - .nanoseconds(1))
        let beforeTheDelay = fixture.transport.requests.count
        await fixture.advance(by: .nanoseconds(1))
        await fixture.settle()
        let afterTheDelay = fixture.transport.requests.count
        try #require(afterTheDelay == 2, "the search did not go again after the server's delay")
        await fixture.transport.next().respond(status: 200, body: #"{"results":[],"limited":false}"#)
        let found = await search.value
        let refused = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.read(
                SearchUserDirectory(request: SearchUserDirectoryRequest(searchTerm: "alic", limit: 10)), scope: fixture.scope, options: options)
        }
        await fixture.transport.next().respond(status: 403, body: #"{"errcode":"M_FORBIDDEN"}"#)
        let forbidden = await refused.value

        // Assert
        #expect(beforeTheDelay == 1)
        #expect(found.failure == nil)
        #expect(fixture.transport.requests.count == 3)
        #expect(forbidden.failure == .rejected(.forbidden, status: 403))
    }

    /// A request that must not wait offline fails at once with `noPath`; one that may wait goes out as soon
    /// as the path is satisfied again, with nothing sent meanwhile.
    @Test func offlineRequestsFailOrWaitPerTheirBehaviour() async throws {
        // Arrange
        let fixture = try CoordinatorFixture(responder: { _ in .respond(status: 200, headers: [:], body: Array(#"{"capabilities":{}}"#.utf8)) })
        let result = await following(fixture) { network in
            await network.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
            await network.observe(.pathUnsatisfied)

            // Act
            let immediate = await outcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(
                    GetCapabilities(), scope: fixture.scope,
                    options: ReadOptions(base: SendOptions(whenOffline: .failImmediately, trace: .random())))
            }
            let waiting = fixture.call { () throws(NetworkFailure) in
                try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
            }
            await fixture.settle()
            let sentWhileOffline = fixture.transport.requests.count
            await network.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
            return OfflineObservation(immediate: immediate.failure, sentWhileOffline: sentWhileOffline, waited: await waiting.value.failure)
        }

        // Assert
        #expect(result.immediate == .connectivity(.noPath))
        #expect(result.sentWhileOffline == 0)
        #expect(result.waited == nil)
        #expect(fixture.transport.requests.count == 1)
    }

    /// Identical reads in flight share one exchange; a caller that leaves does not cancel it for the others. Only the
    /// first request is left to the test, so a read that failed to join gets an answer of its own instead of waiting.
    @Test func identicalReadsShareOneExchange() async throws {
        // Arrange
        let held = HeldRequest(held: 1, otherwise: .respond(status: 200, headers: [:], body: Array(#"{"capabilities":{}}"#.utf8)))
        let fixture = try CoordinatorFixture(responder: held.responder)
        let read = { @Sendable () -> Task<Result<Received<ServerCapabilities>, NetworkFailure>, Never> in
            fixture.call { () throws(NetworkFailure) in
                try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
            }
        }

        // Act
        let first = read()
        let second = read()
        let leaving = read()
        let exchange = await fixture.transport.next()
        await fixture.settle()
        let callersBeforeLeave = fixture.coordinator.callersInFlight
        leaving.cancel()
        let left = await leaving.value
        await fixture.settle()
        let endingAfterLeave = exchange.ending
        exchange.respond(status: 200, body: #"{"capabilities":{"m.change_password":{"enabled":false}}}"#)
        let answers = [await first.value, await second.value]

        // Assert
        #expect(fixture.transport.requests.count == 1)
        #expect(callersBeforeLeave == 3)
        #expect(left.failure == .cancelled)
        #expect(endingAfterLeave == .running)
        #expect(answers.allSatisfy { $0.failure == nil })
    }

    /// When every caller of a shared read leaves, the exchange is cancelled on the wire.
    @Test func lastCallerLeavingCancelsTheExchange() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let caller = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        let exchange = await fixture.transport.next()

        // Act
        caller.cancel()
        let result = await caller.value
        await fixture.settle()

        // Assert
        #expect(result.failure == .cancelled)
        #expect(exchange.ending == .cancelled)
    }

    /// A keyed read that failed with a 404 is answered from the negative cache for one minute, then asked
    /// again; a second failure keeps it cached for two minutes (ES 1.3.5).
    @Test func negativeCacheAnswersUntilBackoffEndsAndDoubles() async throws {
        // Arrange
        let fixture = try CoordinatorFixture(responder: { _ in .respond(status: 404, headers: ["Content-Type": "application/json"], body: Array(#"{"errcode":"M_NOT_FOUND"}"#.utf8)) })
        let user = try UserId("@gone:remote.test")
        let read = { @Sendable () async -> NetworkFailure? in
            await outcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(
                    GetUserProfile(userId: user), scope: fixture.scope,
                    options: ReadOptions(base: fixture.options(), negativeCaching: .key(.profile(user))))
            }.failure
        }

        // Act
        let first = await read()
        let cached = await read()
        let afterCachedCount = fixture.transport.requests.count
        await fixture.advance(by: .seconds(60))
        let second = await read()
        await fixture.advance(by: .seconds(119))
        _ = await read()
        let beforeDoubledEnds = fixture.transport.requests.count
        await fixture.advance(by: .seconds(1))
        _ = await read()

        // Assert
        #expect(first == .rejected(.notFound, status: 404))
        #expect(cached == .rejected(.notFound, status: 404))
        #expect(second == .rejected(.notFound, status: 404))
        #expect(afterCachedCount == 1)
        #expect(beforeDoubledEnds == 2)
        #expect(fixture.transport.requests.count == 3)
    }

    /// Three consecutive failures of requests depending on a remote server open its breaker: the next request
    /// waits 30 s, then goes as the probe, and requests to other servers are never delayed.
    @Test func breakerOpensAfterThreeFailuresAndProbesAfterThirtySeconds() async throws {
        // Arrange
        let dead = try ServerName("dead.test")
        let fixture = try CoordinatorFixture(responder: { request in
            request.url.path().contains("alive.test") ? .emptyObject : .respond(status: 502, headers: [:], body: [])
        })
        let deadUser = try UserId("@u:dead.test")
        let aliveUser = try UserId("@u:alive.test")
        let read = { @Sendable (user: UserId, server: ServerName) async -> NetworkFailure? in
            await outcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(
                    GetUserProfile(userId: user), scope: fixture.scope,
                    options: ReadOptions(base: fixture.options(dependency: .remoteServer(server))))
            }.failure
        }
        for _ in 0..<3 {
            _ = await read(deadUser, dead)
        }

        // Act
        let state = fixture.coordinator.breakers.state(of: dead)
        let blocked = fixture.start("test.blocked") { await read(deadUser, dead) }
        let alive = await read(aliveUser, try ServerName("alive.test"))
        await fixture.advance(by: .seconds(30) - .nanoseconds(1))
        let sentWhileOpen = fixture.transport.requests.count
        await fixture.advance(by: .nanoseconds(1))
        let probe = await blocked.value

        // Assert
        #expect(state == .open(until: ClockReading(sinceOrigin: .seconds(30)), level: 0))
        #expect(alive == nil)
        #expect(sentWhileOpen == 4)
        #expect(probe == .serverUnavailable(status: 502))
        #expect(fixture.transport.requests.count == 5)
        #expect(fixture.coordinator.breakers.state(of: dead) == .open(until: ClockReading(sinceOrigin: .seconds(90)), level: 1))
    }

    /// The sync class admits one request at a time: a second `/sync` waits for the first, never runs beside it.
    @Test func syncClassRunsOneRequestAtATime() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let sync = { @Sendable (since: SyncToken?) -> Task<Result<Received<RawResponseBody>, NetworkFailure>, Never> in
            fixture.call { () throws(NetworkFailure) in
                try await fixture.coordinator.send(
                    Sync(since: since, serverTimeout: .seconds(30), profile: .longPoll(serverTimeout: .seconds(30), attempt: 0)),
                    scope: fixture.scope, options: fixture.options())
            }
        }
        let token = try SyncToken("s0")

        // Act
        let first = sync(nil)
        let second = sync(token)
        let firstExchange = await fixture.transport.next()
        await fixture.settle()
        let concurrent = fixture.transport.requests.count
        firstExchange.respond(status: 200, body: #"{"next_batch":"s1"}"#)
        await fixture.transport.next().respond(status: 200, body: #"{"next_batch":"s2"}"#)
        let failures = [await first.value.failure, await second.value.failure]

        // Assert
        #expect(concurrent == 1)
        #expect(failures == [nil, nil])
        #expect(fixture.transport.requests.count == 2)
    }

    /// A token refresh waits until the path has been satisfied for 5 s, so it is never sent into a network that
    /// is still associating (ES 1.3.7, attacks R1-B11, R1-P12).
    @Test func refreshWaitsForFiveSecondsOfStablePath() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let result = await following(fixture) { network in
            await network.observe(.pathUnsatisfied)
            await network.observe(.pathSatisfied(PrimaryInterface(name: "en0")))

            // Act
            let refreshed = fixture.call { () throws(NetworkFailure) in
                try await fixture.coordinator.send(
                    Refresh(request: RefreshRequest(refreshToken: RefreshToken("refresh-1"))), scope: fixture.scope,
                    options: fixture.options())
            }
            await network.advance(by: .seconds(5) - .nanoseconds(1))
            let sentBeforeStable = fixture.transport.requests.count
            await network.advance(by: .nanoseconds(1))
            await fixture.transport.next().respond(status: 200, body: #"{"access_token":"token-1"}"#)
            return StableObservation(sentBeforeStable: sentBeforeStable, failure: await refreshed.value.failure)
        }

        // Assert
        #expect(result.sentBeforeStable == 0)
        #expect(result.failure == nil)
        #expect(fixture.transport.requests.count == 1)
    }
}

/// What the offline test saw.
private struct OfflineObservation: Sendable {
    /// The failure of the request that must not wait.
    let immediate: NetworkFailure?
    /// Requests on the wire while offline.
    let sentWhileOffline: Int
    /// The failure of the request that waited, `nil` when it succeeded.
    let waited: NetworkFailure?
}

/// What the stable-path test saw.
private struct StableObservation: Sendable {
    /// Requests on the wire before 5 s of stable path.
    let sentBeforeStable: Int
    /// The refresh's failure, `nil` when it succeeded.
    let failure: NetworkFailure?
}
