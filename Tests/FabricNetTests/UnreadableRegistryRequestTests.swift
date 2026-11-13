import FabricAPI
import FabricCore
import FabricNet
import FabricTestTime
import Testing

/// A request's homeserver comes from the registry. While the registry cannot be read, that says nothing about the
/// account: the request waits and looks again instead of failing as not signed in, which the sync loop would take for
/// the end of the session (the quit sheet then dropped the account's reason, and the app quit without asking). Only an
/// account the registry says is not there fails as not signed in.
struct UnreadableRegistryRequestTests {
    /// A request made while the registry cannot be read sends nothing and does not fail; once the registry reads again,
    /// it goes after the backoff it waited on the coordinator's clock, and succeeds.
    @Test func requestWaitsWhileTheRegistryCannotBeReadAndGoesOnceItCan() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        fixture.registry.set(.unreadable)
        let read = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        await fixture.settle()
        let sentWhileUnreadable = fixture.transport.requests.count
        let lookupsWhileUnreadable = fixture.registry.lookupCount
        let sleepersWhileUnreadable = fixture.time.sleeperCount

        // Act
        fixture.registry.set(.readable)
        await fixture.advance(by: .seconds(2))
        await fixture.settle()
        try #require(fixture.transport.requests.count == 1, "the request did not go once the registry could be read again")
        await fixture.transport.next().respond(status: 200, body: #"{"capabilities":{}}"#)
        let failure = await read.value.failure

        // Assert
        #expect(sentWhileUnreadable == 0)
        #expect(lookupsWhileUnreadable == 1)
        #expect(sleepersWhileUnreadable == 1)
        #expect(failure == nil)
        #expect(fixture.registry.lookupCount == 2)
        #expect(fixture.transport.requests.count == 1)
    }

    /// An account the registry reads and does not hold still fails at once as not signed in, sending nothing.
    @Test func accountTheRegistryDoesNotHoldFailsAsNotSignedIn() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let absent = try AccountKey("fedcba9876543210fedcba9876543210")

        // Act
        let failure = await fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetCapabilities(), scope: .account(absent), options: ReadOptions(base: fixture.options()))
        }.value.failure

        // Assert
        #expect(failure == .authentication(.notSignedIn))
        #expect(fixture.transport.requests.isEmpty)
    }

    /// A request cancelled while it waits for the registry ends as cancelled, never as not signed in.
    @Test func requestCancelledWhileTheRegistryCannotBeReadEndsCancelled() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        fixture.registry.set(.unreadable)
        let read = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        await fixture.settle()

        // Act
        read.cancel()
        let failure = await read.value.failure

        // Assert
        #expect(failure == .cancelled)
        #expect(fixture.transport.requests.isEmpty)
    }
}
