import FabricAPI
import FabricCore
import FabricNet
import Testing

/// One wire exchange is one piece of evidence: single flight, breakers, the negative cache and connectivity
/// hear each exchange once, however many callers it served (ES 1.3.5, C51; weaker oracle: coordinator
/// internals over a scripted wire and a manual clock).
struct ExchangeEffectsTests {
    /// Three identical keyed reads that depend on a remote server join one exchange answered 503: the
    /// breaker counts one failure, the negative cache backs off one minute, and the answer keeps the
    /// homeserver online. The backoff is probed by reads of the same key that skip the breaker, so a
    /// breaker opened by miscounting fails the breaker assertion instead of holding the probe reads.
    @Test func joinedReadsOfOneFailedExchangeRecordOneFailure() async throws {
        // Arrange
        let held = HeldRequest(held: 1, otherwise: .respond(status: 200, headers: [:], body: Array(#"{"displayname":"U"}"#.utf8)))
        let fixture = try CoordinatorFixture(responder: held.responder)
        let remote = try ServerName("remote.test")
        let user = try UserId("@u:remote.test")
        let read = { @Sendable (dependency: RemoteDependency) async -> NetworkFailure? in
            await outcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(
                    GetUserProfile(userId: user), scope: fixture.scope,
                    options: ReadOptions(base: fixture.options(dependency: dependency), negativeCaching: .key(.profile(user))))
            }.failure
        }
        async let first = read(.remoteServer(remote))
        async let second = read(.remoteServer(remote))
        async let third = read(.remoteServer(remote))
        let exchange = await fixture.transport.next()
        await fixture.waitForJoinedCallers(3)
        let requestsWhileShared = fixture.transport.requests.count

        // Act
        exchange.respond(status: 503, headers: ["Content-Type": "text/html"], body: "<html>busy</html>")
        let failures = [await first, await second, await third]
        let breaker = fixture.coordinator.breakers.state(of: remote)
        let connectivity = await fixture.coordinator.connectivity(of: fixture.homeserver)
        fixture.clock.advance(by: .seconds(59))
        let cachedBeforeBackoffEnds = await read(.homeserverOnly)
        let requestsBeforeBackoffEnds = fixture.transport.requests.count
        fixture.clock.advance(by: .seconds(1))
        let afterBackoff = await read(.homeserverOnly)

        // Assert
        #expect(requestsWhileShared == 1)
        #expect(failures == Array(repeating: .serverUnavailable(status: 503), count: 3))
        #expect(breaker == .closed(consecutiveFailures: 1))
        #expect(connectivity == .online)
        #expect(cachedBeforeBackoffEnds == .serverUnavailable(status: 503))
        #expect(requestsBeforeBackoffEnds == 1)
        #expect(afterBackoff == nil)
        #expect(fixture.transport.requests.count == 2)
    }

    /// Three identical homeserver reads join one exchange that cannot connect: connectivity counts one
    /// failure, so the homeserver stays online (two consecutive failures would make it unreachable).
    @Test func joinedReadsOfOneRefusedExchangeCountOneConnectivityFailure() async throws {
        // Arrange
        let held = HeldRequest(held: 2, otherwise: .respond(status: 200, headers: [:], body: Array(#"{"capabilities":{}}"#.utf8)))
        let fixture = try CoordinatorFixture(responder: held.responder)
        let user = try UserId("@u:fabric.test")
        let online = await outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        let read = { @Sendable () async -> NetworkFailure? in
            await outcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(
                    GetUserProfile(userId: user), scope: fixture.scope,
                    options: ReadOptions(base: fixture.options(), negativeCaching: .key(.profile(user))))
            }.failure
        }
        async let first = read()
        async let second = read()
        async let third = read()
        let exchange = await fixture.transport.next()
        await fixture.waitForJoinedCallers(3)
        let requestsWhileShared = fixture.transport.requests.count

        // Act
        exchange.fail(.cannotConnectToHost, start: .notStarted)
        let failures = [await first, await second, await third]
        let connectivity = await fixture.coordinator.connectivity(of: fixture.homeserver)

        // Assert
        #expect(online.failure == nil)
        #expect(requestsWhileShared == 2)
        #expect(failures == Array(repeating: .connectivity(.refused), count: 3))
        #expect(connectivity == .online)
    }

    /// Six requests to a dead server, all admitted while its breaker was closed, fail one after another: the
    /// first three open the breaker at level 0 for 30 s, and the three late failures leave it there.
    @Test func concurrentFailuresAdmittedWhileClosedOpenTheBreakerAtLevelZero() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let dead = try ServerName("dead.test")
        let users = try (0..<6).map { try UserId("@u\($0):dead.test") }
        async let failures = withTaskGroup(of: NetworkFailure?.self, returning: [NetworkFailure?].self) { group in
            for user in users {
                group.addTask {
                    await outcome { () throws(NetworkFailure) in
                        try await fixture.coordinator.read(
                            GetUserProfile(userId: user), scope: fixture.scope,
                            options: ReadOptions(base: fixture.options(dependency: .remoteServer(dead))))
                    }.failure
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        let exchanges = await fixture.transport.next(6)

        // Act
        exchanges.forEach { $0.respond(status: 502, body: "") }
        let results = await failures
        let state = fixture.coordinator.breakers.state(of: dead)

        // Assert
        #expect(results == Array(repeating: .serverUnavailable(status: 502), count: 6))
        #expect(state == .open(until: NetInstant(sinceOrigin: .seconds(30)), level: 0))
    }

    /// In a half-open breaker a late failure of a regular request changes nothing, the probe's deadline
    /// included; the probe's own failure reopens it one level higher for 60 s.
    @Test func onlyTheProbeFailureReopensAHalfOpenBreakerOneLevelHigher() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let breakers = fixture.coordinator.breakers
        let dead = try ServerName("dead.test")
        for _ in 0..<3 {
            breakers.record(RemoteServerOutcome(server: dead, result: .failed, pass: .regular))
        }
        fixture.clock.advance(by: .seconds(30))
        let probe = breakers.admission(for: dead)

        // Act
        breakers.record(RemoteServerOutcome(server: dead, result: .failed, pass: .regular))
        let afterLateFailure = breakers.state(of: dead)
        let admissionAfterLateFailure = breakers.admission(for: dead)
        breakers.record(RemoteServerOutcome(server: dead, result: .failed, pass: .probe))

        // Assert
        #expect(probe == .probe)
        #expect(afterLateFailure == .halfOpen(level: 0))
        #expect(admissionAfterLateFailure == .blocked(until: NetInstant(sinceOrigin: .seconds(60))))
        #expect(breakers.state(of: dead) == .open(until: NetInstant(sinceOrigin: .seconds(90)), level: 1))
    }

    /// A read issued after the only caller of an identical read left, while the transport has not yet
    /// completed the cancelled exchange, gets an exchange of its own and succeeds instead of inheriting the
    /// cancellation (a thumbnail scrolled away and asked for again by another cell).
    @Test func readArrivingAfterLastCallerLeftStartsItsOwnExchange() async throws {
        // Arrange
        let held = HeldRequest(held: 1, otherwise: .respond(status: 200, headers: [:], body: Array(#"{"capabilities":{}}"#.utf8)))
        let fixture = try CoordinatorFixture(cancellation: .whenTestFinishes, responder: held.responder)
        let read = { @Sendable () async -> NetworkFailure? in
            await outcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
            }.failure
        }
        let leaving = Task { await read() }
        let cancelled = await fixture.transport.next()
        leaving.cancel()
        let left = await leaving.value

        // Act
        async let again = read()
        await settle()
        cancelled.finishCancellation()
        let answer = await again

        // Assert
        #expect(left == .cancelled)
        #expect(cancelled.ending == .cancelled)
        #expect(answer == nil)
        #expect(fixture.transport.requests.count == 2)
    }
}
