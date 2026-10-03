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
        async let firstJoin = outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.send(JoinRoomById(roomId: room), scope: fixture.scope, options: fixture.options())
        }
        await fixture.transport.next().respond(status: 429, headers: ["Retry-After": "30"], body: #"{"errcode":"M_LIMIT_EXCEEDED"}"#)
        let rejected = await firstJoin

        // Act
        async let secondJoin = outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.send(JoinRoomById(roomId: room), scope: fixture.scope, options: fixture.options())
        }
        async let message = outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.send(
                SendMessage(roomId: room, eventType: messageType, txnId: TransactionId.generate(), content: JSONObject()),
                scope: fixture.scope, options: fixture.options())
        }
        let sentFirst = await fixture.transport.next()
        sentFirst.respond(status: 200, body: #"{"event_id":"$sent"}"#)
        _ = await message
        await fixture.clock.advance(by: .seconds(29), step: .seconds(1))
        let beforePauseEnds = fixture.transport.requests.count
        await fixture.clock.advance(by: .seconds(1), step: .milliseconds(100))
        let sentAfterPause = await fixture.transport.next()
        sentAfterPause.respond(status: 200, body: #"{"room_id":"!room:fabric.test"}"#)
        let joined = await secondJoin

        // Assert
        #expect(rejected.failure == .rateLimited(retryAfter: .seconds(30)))
        #expect(sentFirst.request.url.path().contains("/send/m.room.message/"))
        #expect(beforePauseEnds == 2)
        #expect(sentAfterPause.request.url.path().hasSuffix("/join"))
        #expect(joined.failure == nil)
    }

    /// A request that must not wait offline fails at once with `noPath`; one that may wait goes out as soon
    /// as the path is satisfied again, with nothing sent meanwhile.
    @Test func offlineRequestsFailOrWaitPerTheirBehaviour() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let result = await following(fixture.coordinator) { network in
            network.yield(.pathSatisfied(PrimaryInterface(name: "en0")))
            network.yield(.pathUnsatisfied)
            await settle()

            // Act
            let immediate = await outcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(
                    GetCapabilities(), scope: fixture.scope,
                    options: ReadOptions(base: SendOptions(whenOffline: .failImmediately, trace: .random())))
            }
            async let waiting = outcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
            }
            await settle()
            let sentWhileOffline = fixture.transport.requests.count
            network.yield(.pathSatisfied(PrimaryInterface(name: "en0")))
            await fixture.transport.next().respond(status: 200, body: #"{"capabilities":{}}"#)
            return OfflineObservation(immediate: immediate.failure, sentWhileOffline: sentWhileOffline, waited: await waiting.failure)
        }

        // Assert
        #expect(result.immediate == .connectivity(.noPath))
        #expect(result.sentWhileOffline == 0)
        #expect(result.waited == nil)
    }

    /// Identical reads in flight share one exchange; a caller that leaves does not cancel it for the others.
    @Test func identicalReadsShareOneExchange() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let read = { @Sendable () async -> Result<Received<ServerCapabilities>, NetworkFailure> in
            await outcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
            }
        }

        // Act
        async let first = read()
        async let second = read()
        let leaving = Task { await read() }
        let exchange = await fixture.transport.next()
        await settle()
        leaving.cancel()
        let left = await leaving.value
        await settle()
        let endingAfterLeave = exchange.ending
        exchange.respond(status: 200, body: #"{"capabilities":{"m.change_password":{"enabled":false}}}"#)
        let answers = [await first, await second]

        // Assert
        #expect(fixture.transport.requests.count == 1)
        #expect(left.failure == .cancelled)
        #expect(endingAfterLeave == .running)
        #expect(answers.allSatisfy { $0.failure == nil })
    }

    /// When every caller of a shared read leaves, the exchange is cancelled on the wire.
    @Test func lastCallerLeavingCancelsTheExchange() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let caller = Task {
            await outcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
            }
        }
        let exchange = await fixture.transport.next()

        // Act
        caller.cancel()
        let result = await caller.value
        await settle()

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
        fixture.clock.advance(by: .seconds(60))
        let second = await read()
        fixture.clock.advance(by: .seconds(119))
        _ = await read()
        let beforeDoubledEnds = fixture.transport.requests.count
        fixture.clock.advance(by: .seconds(1))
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
        async let blocked = read(deadUser, dead)
        let alive = await read(aliveUser, try ServerName("alive.test"))
        await settle()
        let sentWhileOpen = fixture.transport.requests.count
        await fixture.clock.advance(by: .seconds(30), step: .seconds(1))
        let probe = await blocked

        // Assert
        #expect(state == .open(until: NetInstant(sinceOrigin: .seconds(30)), level: 0))
        #expect(alive == nil)
        #expect(sentWhileOpen == 4)
        #expect(probe == .serverUnavailable(status: 502))
        #expect(fixture.transport.requests.count == 5)
        #expect(fixture.coordinator.breakers.state(of: dead) == .open(until: NetInstant(sinceOrigin: .seconds(90)), level: 1))
    }

    /// The sync class admits one request at a time: a second `/sync` waits for the first, never runs beside it.
    @Test func syncClassRunsOneRequestAtATime() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let sync = { @Sendable (since: SyncToken?) async -> NetworkFailure? in
            await outcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(
                    Sync(since: since, serverTimeout: .seconds(30), profile: .longPoll(serverTimeout: .seconds(30), attempt: 0)),
                    scope: fixture.scope, options: fixture.options())
            }.failure
        }
        let token = try SyncToken("s0")

        // Act
        async let first = sync(nil)
        async let second = sync(token)
        let firstExchange = await fixture.transport.next()
        await settle()
        let concurrent = fixture.transport.requests.count
        firstExchange.respond(status: 200, body: #"{"next_batch":"s1"}"#)
        await fixture.transport.next().respond(status: 200, body: #"{"next_batch":"s2"}"#)
        let failures = [await first, await second]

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
        let result = await following(fixture.coordinator) { network in
            network.yield(.pathUnsatisfied)
            network.yield(.pathSatisfied(PrimaryInterface(name: "en0")))
            await settle()

            // Act
            async let refreshed = outcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(
                    Refresh(request: RefreshRequest(refreshToken: RefreshToken("refresh-1"))), scope: fixture.scope,
                    options: fixture.options())
            }
            await fixture.clock.advance(by: .milliseconds(4_900), step: .milliseconds(100))
            let sentBeforeStable = fixture.transport.requests.count
            await fixture.clock.advance(by: .milliseconds(200), step: .milliseconds(100))
            await fixture.transport.next().respond(status: 200, body: #"{"access_token":"token-1"}"#)
            return StableObservation(sentBeforeStable: sentBeforeStable, failure: await refreshed.failure)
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
