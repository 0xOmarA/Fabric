import FabricAPI
import FabricCore
import FabricNet
import Testing

/// The coordinator's census choke points (backbone 6.4, CR-W13-70): exchanges in flight, shareable reads, deadline
/// watches, the clock's sleepers, negative-cache entries and admission waiters each count while their request needs
/// them and return to the baseline once it ended. Over a scripted wire and a manual clock; every reading follows
/// `settle()`.
struct CoordinatorCensusTests {
    /// Exchanges on the wire.
    private static let inFlight = CensusMeasure.live(CensusName("net.inFlight"))
    /// Shareable exchanges by key.
    private static let singleFlight = CensusMeasure.live(CensusName("net.singleFlight"))
    /// Deadline watches.
    private static let deadlineWatches = CensusMeasure.live(CensusName("net.deadlineWatches"))
    /// The coordinator clock's sleepers.
    private static let clockSleepers = CensusMeasure.live(CensusName("timers.clockSleepers"))
    /// Remembered failures.
    private static let negativeCache = CensusMeasure.live(CensusName("net.negativeCache"))
    /// Requests held at admission.
    private static let admissionWaiters = CensusMeasure.live(CensusName("net.admissionWaiters"))

    /// Three identical reads share one exchange: while it is on the wire the census holds one exchange, one shareable
    /// key, one deadline watch per caller and their sleepers; once it is answered every count is back at the baseline.
    @Test func sharedReadCountsItsExchangeKeyAndWatchesUntilItIsAnswered() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let before = fixture.census.snapshot()
        let callers = (0..<3).map { _ in
            fixture.call { () throws(NetworkFailure) in
                try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
            }
        }
        let exchange = await fixture.transport.next()
        await fixture.settle()
        let onTheWire = fixture.census.snapshot()

        // Act
        exchange.respond(status: 200, body: #"{"capabilities":{}}"#)
        for caller in callers {
            _ = await caller.value
        }
        await fixture.settle()

        // Assert
        #expect(onTheWire[Self.inFlight] == 1)
        #expect(onTheWire[Self.singleFlight] == 1)
        #expect(onTheWire[Self.deadlineWatches] == 3)
        #expect(onTheWire[Self.clockSleepers] == 3)
        #expect(try fixture.census.snapshot().difference(from: before).isEmpty)
    }

    /// A keyed read answered 404 leaves one remembered failure; the success of the same key after the backoff forgets
    /// it, and the census is back at the baseline.
    @Test func negativeCacheEntryCountsUntilASuccessForgetsIt() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let user = try UserId("@u:fabric.test")
        let read = {
            fixture.call { () throws(NetworkFailure) in
                try await fixture.coordinator.read(
                    GetUserProfile(userId: user), scope: fixture.scope,
                    options: ReadOptions(base: fixture.options(), negativeCaching: .key(.profile(user))))
            }
        }
        let before = fixture.census.snapshot()
        let first = read()
        await fixture.transport.next().respond(status: 404, body: #"{"errcode":"M_NOT_FOUND"}"#)
        _ = await first.value
        await fixture.settle()
        let remembered = fixture.census.snapshot()[Self.negativeCache]

        // Act
        await fixture.advance(by: .seconds(60))
        let second = read()
        await fixture.transport.next().respond(status: 200, body: #"{"displayname":"U"}"#)
        _ = await second.value
        await fixture.settle()

        // Assert
        #expect(remembered == 1)
        #expect(try fixture.census.snapshot().difference(from: before).isEmpty)
    }

    /// A join paused by a 429 waits at admission as one admission waiter until the pause ends and it goes out; once it
    /// is answered the waiter count is back at zero.
    @Test func requestHeldByAPauseCountsAsAnAdmissionWaiterUntilItGoesOut() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let room = try RoomId("!room:fabric.test")
        let join = {
            fixture.call { () throws(NetworkFailure) in
                try await fixture.coordinator.send(JoinRoomById(roomId: room), scope: fixture.scope, options: fixture.options())
            }
        }
        let first = join()
        await fixture.transport.next().respond(status: 429, headers: ["Retry-After": "30"], body: #"{"errcode":"M_LIMIT_EXCEEDED"}"#)
        _ = await first.value
        let second = join()
        await fixture.settle()
        let held = fixture.census.snapshot()[Self.admissionWaiters]

        // Act
        await fixture.advance(by: .seconds(30))
        await fixture.transport.next().respond(status: 200, body: #"{"room_id":"!room:fabric.test"}"#)
        _ = await second.value
        await fixture.settle()

        // Assert
        #expect(held == 1)
        #expect(fixture.census.snapshot()[Self.admissionWaiters] == 0)
        #expect(fixture.census.snapshot()[Self.inFlight] == 0)
        #expect(fixture.census.snapshot()[Self.clockSleepers] == 0)
    }
}
