import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// A yield's wait for the refresh in flight (EI 1.10, backbone 3.3) on a manual clock: the yield races the refresh's
/// end against its limit with `OpenedClock.wait`, so the test moves the limit to its last nanosecond and past it and
/// reads the outcome after the refresher settled.
@Suite(.scratchDirectory)
struct RefresherYieldTests {
    /// A yield waits until the last nanosecond of its 5 s limit for a refresh on the wire, then abandons it: the
    /// in-flight mark stays for the next owner and every later call answers that ownership was lost.
    @Test func aYieldAbandonsARefreshStillOnTheWireExactlyAtItsLimitAndLeavesItInFlight() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        let gate = Gate()
        fixture.sender.script(.refresh, .held(gate, RefresherFixture.refreshed("access-1", "refresh-1")))
        let refresher = fixture.refresher
        let refreshing = fixture.time.activity.root("test.refresh") { _ = await refresher.refresh(after: .initial) }
        await gate.waitForArrivals(1)
        let returned = ReturnFlag()
        let yielding = fixture.time.activity.root("test.yield") {
            let finish = await refresher.finishInFlight(within: .seconds(5))
            returned.mark()
            return finish
        }
        await fixture.time.continuous.sleepers(atLeast: 1)

        // Act
        await fixture.time.advance(by: .seconds(5) - .nanoseconds(1))
        let returnedBeforeTheLimit = returned.isMarked
        await fixture.time.advance(by: .nanoseconds(1))
        let finish = await yielding.value
        await refreshing.value
        gate.open()
        let later = await refresher.refresh(after: .initial)
        let row = try await fixture.row()
        await fixture.writer.release()

        // Assert
        #expect(returnedBeforeTheLimit == false)
        #expect(finish == .abandoned)
        #expect(later == .ownershipLost)
        #expect(row.refreshState == .inFlight)
        #expect(row.generation == .initial)
        #expect(fixture.sender.requests(.refresh).count == 1)
    }

    /// A refresh that ends within the limit settles the yield at once: the clock never reaches the limit.
    @Test func aYieldSettlesAsSoonAsTheRefreshOnTheWireEndsWithinItsLimit() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        let gate = Gate()
        fixture.sender.script(.refresh, .held(gate, RefresherFixture.refreshed("access-1", "refresh-1")))
        let refresher = fixture.refresher
        let refreshing = fixture.time.activity.root("test.refresh") { _ = await refresher.refresh(after: .initial) }
        await gate.waitForArrivals(1)
        let yielding = fixture.time.activity.root("test.yield") { await refresher.finishInFlight(within: .seconds(5)) }
        await fixture.time.continuous.sleepers(atLeast: 1)

        // Act
        gate.open()
        let finish = await yielding.value
        await refreshing.value
        let row = try await fixture.row()
        await fixture.writer.release()

        // Assert
        #expect(finish == .settled)
        #expect(fixture.time.continuous.now.offset == .zero)
        #expect(row.refreshState == .idle)
        #expect(row.generation == (try CredentialGeneration(1)))
    }
}
