import FabricAPI
import FabricCore
import FabricNet
import Testing

/// The idle budget and the credential edge (ES 1.3.7, 1.3.9).
struct IdleAndCredentialTests {
    /// Ten idle minutes with wakes, path losses and interface changes issue no request and leave no timer
    /// behind: the coordinator acts only for callers (coordinator-level counterpart of ES-B12 and part of
    /// C75; weaker scope: the process-level test of ES-B12 is W13.1's).
    @Test func idleCoordinatorIssuesNoRequestWithoutCallers() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let observed = await following(fixture) { network -> IdleObservation in
            await network.observe(.pathSatisfied(PrimaryInterface(name: "en0")))

            // Act
            for minute in 0..<10 {
                switch minute % 3 {
                case 0: await network.observe(.wake)
                case 1: await network.observe(.pathSatisfied(PrimaryInterface(name: minute % 2 == 0 ? "en0" : "utun4")))
                default:
                    await network.observe(.pathUnsatisfied)
                    await network.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
                }
                await settle()
                await network.advance(by: .seconds(60), step: .seconds(1))
            }
            return IdleObservation(
                epoch: await fixture.coordinator.currentEpoch.value, sleepers: fixture.clock.sleeperCount,
                inFlight: fixture.coordinator.exchangesInFlight)
        }

        // Assert
        #expect(fixture.transport.requests.isEmpty)
        #expect(observed.epoch >= 7)
        #expect(observed.sleepers == 0)
        #expect(observed.inFlight == 0)
    }

    /// A token rejected for generation 0 is reported once; the credential layer names a newer generation and
    /// the same bytes are resent once with the new token (ES 1.3.7, C57).
    @Test func rejectedTokenIsResentOnceWithTheNewerGeneration() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let generation1 = try CredentialGeneration(1)
        fixture.credentials.scriptRecoveries([.retry(with: generation1)])
        async let read = outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        let first = await fixture.transport.next()

        // Act
        fixture.credentials.set(.token(AccessToken("token-1"), generation1, .member))
        first.respond(status: 401, body: #"{"errcode":"M_UNKNOWN_TOKEN"}"#)
        let second = await fixture.transport.next()
        second.respond(status: 200, body: #"{"capabilities":{}}"#)
        let failure = await read.failure

        // Assert
        #expect(failure == nil)
        #expect(first.request.authorization == .bearer(AccessToken("token-0")))
        #expect(second.request.authorization == .bearer(AccessToken("token-1")))
        #expect(fixture.credentials.rejections == [TokenRejection(account: fixture.account, generation: .initial, softLogout: .hard)])
    }

    /// A reader waits for the owner's refresh instead of refreshing, then resends; a soft logout ends the
    /// request with `notSignedIn`, whose class parks work (backbone 5.1).
    @Test func readerWaitsForOwnerAndSoftLogoutEndsTheRequest() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        fixture.credentials.scriptRecoveries([.waitForOwner, .softLoggedOut])
        async let read = outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        await fixture.transport.next().respond(status: 401, body: #"{"errcode":"M_UNKNOWN_TOKEN","soft_logout":true}"#)
        await fixture.credentials.waitForRejections(atLeast: 1)
        await settle()
        let sentWhileWaiting = fixture.transport.requests.count

        // Act
        fixture.credentials.set(.token(AccessToken("token-1"), try CredentialGeneration(1), .member))
        await fixture.transport.next().respond(status: 401, body: #"{"errcode":"M_UNKNOWN_TOKEN","soft_logout":true}"#)
        let failure = await read.failure

        // Assert
        #expect(sentWhileWaiting == 1)
        #expect(failure == .authentication(.notSignedIn))
        #expect(fixture.credentials.rejections.map(\.softLogout) == [.soft, .soft])
    }

    /// An unavailable token (Keychain locked) makes the request wait for the next credential change, never
    /// fail into a sign-in prompt (C56, C99).
    @Test func unavailableTokenWaitsForTheNextCredentialChange() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        fixture.credentials.set(.unavailable(.locked))
        async let read = outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        await settle()
        let sentWhileLocked = fixture.transport.requests.count

        // Act
        fixture.credentials.set(.token(AccessToken("token-2"), try CredentialGeneration(2), .member))
        let exchange = await fixture.transport.next()
        exchange.respond(status: 200, body: #"{"capabilities":{}}"#)
        let failure = await read.failure

        // Assert
        #expect(sentWhileLocked == 0)
        #expect(exchange.request.authorization == .bearer(AccessToken("token-2")))
        #expect(failure == nil)
    }

    /// A source that starts every subscription with the generation it last saw, while the Keychain is locked:
    /// the request sends nothing and reads the credentials a bounded number of times instead of
    /// re-subscribing and re-reading in a loop; the unlock makes the same generation readable again and the
    /// request goes out exactly once with that token (ES 1.3.9, C56, C99).
    @Test func lockedSealingKeyWithReplayingSourceNeverSpinsAndUnlockAtSameGenerationSendsOnce() async throws {
        // Arrange
        let credentials = ScriptedCredentials(subscription: .replaysLastGeneration)
        let fixture = try CoordinatorFixture(credentials: credentials)
        credentials.set(.unavailable(.locked))
        async let read = outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        await credentials.waitForReads(atLeast: 2)
        let readsWhileLocked = credentials.reads
        await settle(turns: 2_000)
        let readsAfterWaiting = credentials.reads
        let sentWhileLocked = fixture.transport.requests.count

        // Act
        credentials.set(.token(AccessToken("token-0"), .initial, .member))
        let exchange = await fixture.transport.next()
        exchange.respond(status: 200, body: #"{"capabilities":{}}"#)
        let failure = await read.failure
        await settle()

        // Assert
        #expect(sentWhileLocked == 0)
        #expect((1...2).contains(readsWhileLocked))
        #expect(readsAfterWaiting == readsWhileLocked)
        #expect(failure == nil)
        #expect(fixture.transport.requests.count == 1)
        #expect(exchange.request.authorization == .bearer(AccessToken("token-0")))
    }

    /// A read that retries under the central policy waits the backoff after a 503 and succeeds on the next
    /// attempt, carrying the attempt number in its trace.
    @Test func retryingReadBacksOffAfterServerErrorThenSucceeds() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        async let read = outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.read(
                GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options(), retry: .retryRead(.userVisible)))
        }
        await fixture.transport.next().respond(status: 503, headers: ["Content-Type": "text/html"], body: "<html>busy</html>")

        // Act
        await fixture.clock.waitForSleeper(dueWithin: .seconds(2))
        await fixture.clock.advance(by: .seconds(2), step: .milliseconds(100))
        await fixture.transport.next().respond(status: 200, body: #"{"capabilities":{}}"#)
        let received = await read

        // Assert
        #expect((try? received.get())?.trace.attempt == 2)
        #expect(fixture.transport.requests.count == 2)
    }
}

/// What the idle test saw.
private struct IdleObservation: Sendable {
    /// The epoch reached.
    let epoch: Int
    /// Sleepers left on the clock.
    let sleepers: Int
    /// Exchanges in flight.
    let inFlight: Int
}
