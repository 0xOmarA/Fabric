import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// `AccessDemand` on the manual clock (agent access 2.4): a call demands its account for 120 seconds; a queued,
/// running or waiting agent operation demands it, one that needs the user or is final does not; a status change that
/// arrives as a commit updates the set without a timer; a hold demands until released.
@Suite(.scratchDirectory)
struct AccessDemandTests {
    /// A call demands its account until its 120 seconds end on the clock, and not a moment longer: the window's timer
    /// publishes the empty set when the window ends, so serving drops the account without another call or commit.
    @Test func callWindowEndsWithAPublishedEmptySetAtTwoMinutes() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sink = RecordingDemandSink()
        let demand = AccessDemand(time: time.timeSource, operations: MemoryDemandOperations(), sink: sink)

        // Act
        await demand.called([AccessWorld.aliceKey])
        await time.continuous.sleepers(atLeast: 1)
        await time.advance(by: .seconds(119))
        let justBefore = await demand.demanded
        await time.advance(by: .seconds(1))
        let after = await demand.demanded
        await demand.stop()

        // Assert
        #expect(justBefore == [AccessWorld.aliceKey])
        #expect(after == [])
        #expect(sink.published == [[AccessWorld.aliceKey], []])
    }

    /// The operation rule follows the statuses at each change of the account: a `waiting` operation demands the
    /// account; once it needs the user, or waits for the user in Fabric, it demands nothing; queued and running ones
    /// demand it, final ones do not. No clock moves: every change is a commit's wakeup.
    @Test func operationsDemandTheirAccountByStatus() async throws {
        // Arrange
        let time = ManualTimeSource()
        let operations = MemoryDemandOperations()
        let demand = AccessDemand(time: time.timeSource, operations: operations, sink: RecordingDemandSink())
        await demand.follow([AccessWorld.aliceKey])
        let parked = NeedsUserReason(
            wait: .forYouInFabric, sentence: "Fabric needs your password to finish this.", destination: .parkedIntent(CommandID.random()),
            answer: .parkSheet(.interactiveAuthRequired))
        let statuses: [[KindStatus]] = [
            [.waiting(.forNetwork)], [.needsUser(parked)], [.waiting(.forYouInFabric)], [.queued], [.running(.unmeasured)],
            [.cancelled, .failed(.terminal(.gaveUp))], [],
        ]
        var demanded: [Bool] = []

        // Act
        for values in statuses {
            operations.set(AccessWorld.aliceKey, values)
            await time.settle()
            demanded.append(await demand.demanded.contains(AccessWorld.aliceKey))
        }
        await demand.stop()

        // Assert
        #expect(demanded == [true, false, false, true, true, false, false])
    }

    /// The account is taken away from programs while its operation statuses are being read: the reading, which says
    /// a queued operation demands the account, lands after `follow` dropped it and is not applied, so the account is not
    /// demanded and the background part stops owning it. Before, the late reading put it back with no watch left to
    /// remove it, and the account stayed owned and syncing until the background part restarted.
    @Test
    func aStatusReadThatLandsAfterTheAccountWasTakenAwayIsDropped() async throws {
        // Arrange
        let time = ManualTimeSource()
        let operations = HeldDemandOperations()
        let sink = RecordingDemandSink()
        let demand = AccessDemand(time: time.timeSource, operations: operations, sink: sink)
        await demand.follow([AccessWorld.aliceKey])
        var entered = operations.entered.makeAsyncIterator()
        _ = await entered.next()

        // Act
        await demand.follow([])
        operations.release()
        await time.settle()
        let demanded = await demand.demanded
        await demand.stop()

        // Assert
        #expect(demanded == [])
        #expect(!sink.published.contains { $0.contains(AccessWorld.aliceKey) })
    }

    /// A hold demands its account until it is released, and a merely followed account with no call, hold or
    /// operation demands nothing.
    @Test func holdDemandsUntilReleased() async throws {
        // Arrange
        let time = ManualTimeSource()
        let demand = AccessDemand(time: time.timeSource, operations: MemoryDemandOperations(), sink: RecordingDemandSink())
        await demand.follow([AccessWorld.aliceKey, AccessWorld.bobKey])
        await time.settle()

        // Act
        let idle = await demand.demanded
        let hold = await demand.hold(AccessWorld.bobKey)
        let held = await demand.demanded
        await demand.release(hold)
        let released = await demand.demanded
        await demand.stop()

        // Assert
        #expect(idle == [])
        #expect(held == [AccessWorld.bobKey])
        #expect(released == [])
    }

    /// A tool call demands the accounts it resolved: the server tells the demand at step 8.
    @Test func toolCallDemandsTheAccountItResolved() async throws {
        // Arrange
        let world = CommandWorld()
        let server = world.server(try AccessCatalog { NameLength.self }, standings: ["approved": AccessWorld.aliceAndBob], facts: FixedFacts(accounts: [:], rooms: [:]))

        // Act
        _ = await server.callTool(try AccessWorld.call("name_length", #"{"account":"@bob:example.org","name":"x"}"#), for: AccessWorld.peer())
        let demanded = await world.demand.demanded
        await world.finish()

        // Assert
        #expect(demanded == [AccessWorld.bobKey])
    }
}

/// Operation statuses whose read holds until `release()`: the read says a queued operation, which demands its account.
private final class HeldDemandOperations: DemandOperationsSource {
    /// The held read and whether the reads are released.
    private let state = Mutex<(waiting: CheckedContinuation<Void, Never>?, released: Bool)>((nil, false))
    /// Where each read's arrival is told.
    private let arrivals: AsyncStream<Void>.Continuation
    /// One element per read that arrived.
    let entered: AsyncStream<Void>

    /// Reads held until released.
    init() {
        (entered, arrivals) = AsyncStream<Void>.makeStream()
    }

    /// Waits for `release()`, then answers one queued operation.
    func statuses(of account: AccountKey) async throws(StoreFailure) -> [KindStatus] {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let released = state.withLock { state -> Bool in
                if !state.released {
                    state.waiting = waiter
                }
                return state.released
            }
            arrivals.yield(())
            if released {
                waiter.resume()
            }
        }
        return [.queued]
    }

    /// No wakeups.
    func changes(of account: AccountKey) -> TrackedStream<Void> {
        TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1)).stream
    }

    /// Lets the held read and every later one answer.
    func release() {
        let waiting = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.released = true
            defer { state.waiting = nil }
            return state.waiting
        }
        waiting?.resume()
    }
}
