import FabricAPI
import FabricCore
@testable import FabricNet
import FabricTestTime
import Synchronization
import Testing

/// Every wait of the coordinator is one a manual clock can see (backbone 3.7, CR-W13-19): a caller on the wire is an
/// external wait on `net.exchange`, a caller waiting for a slot, a pause or a credential change is a parked tracked
/// task, and the deadline watch beside each exchange sleeps on the clock. `settle()` therefore returns with nothing
/// running, and the activity's snapshot says exactly what each caller waits for.
struct TrackedWaitTests {
    /// After versions discovery, the two public reads describe independent sign-in methods. Neither
    /// depends on the other or handles a credential.
    @Test func anonymousDiscoveryStartsBothPublicSignInReadsTogether() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let scope = RequestScope.anonymous(fixture.homeserver)
        let metadata = fixture.call("test.metadata") { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetAuthMetadata(), scope: scope, options: ReadOptions(base: fixture.options()))
        }
        let methods = fixture.call("test.methods") { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetLoginFlows(), scope: scope, options: ReadOptions(base: fixture.options()))
        }

        // Act
        await fixture.settle()
        let running = fixture.transport.requests.count
        for _ in 0..<2 {
            await fixture.transport.next().respond(status: 404, headers: ["Content-Type": "application/json"], body: #"{"errcode":"M_UNRECOGNIZED"}"#)
        }
        _ = await metadata.value
        _ = await methods.value
        await fixture.settle()

        // Assert
        #expect(running == 2)
        #expect(fixture.transport.requests.count == 2)
        #expect(fixture.time.activity.snapshot?.live == 0)
    }

    /// A request held by the test parks its caller as an external wait on the network, its deadline watch as a sleeper
    /// due at the first-byte deadline, and leaves nothing running.
    @Test func heldRequestParksItsCallerOnTheNetworkAndItsWatchOnTheClock() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let read = fixture.call("test.read") { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        let exchange = await fixture.transport.next()

        // Act
        await fixture.settle()
        let snapshot = fixture.time.activity.snapshot
        let sleepers = fixture.time.sleepers.map { SleeperRow(label: $0.label, deadline: $0.deadline) }
        exchange.respond(status: 200, body: #"{"capabilities":{}}"#)
        let failure = await read.value.failure
        await fixture.settle()

        // Assert
        #expect(snapshot?.running == [])
        #expect(snapshot?.external == ["net.exchange"])
        #expect(sleepers == [SleeperRow(label: "net.exchange.deadlines", deadline: .seconds(30))])
        #expect(failure == nil)
        #expect(fixture.time.sleeperCount == 0)
        #expect(fixture.time.activity.snapshot?.live == 0)
    }

    /// The coordinator hands a request to its transport on the caller's own tracked task, before the caller parks on the
    /// network (backbone 3.7, CR-W13-168): when the transport receives it, the caller is the one busy task and nothing
    /// waits on `net.exchange` yet, so no host reads as settled while a request it started has not reached its
    /// transport.
    @Test func transportReceivesTheRequestOnTheCallersTaskBeforeItParksOnTheNetwork() async throws {
        // Arrange
        let handOff = HandOffMoment()
        let fixture = try CoordinatorFixture { _ in
            handOff.record()
            return nil
        }
        let read = fixture.call("test.read") { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        let exchange = await fixture.transport.next()

        // Act
        await fixture.settle()
        let settled = fixture.time.activity.snapshot
        exchange.respond(status: 200, body: #"{"capabilities":{}}"#)
        let failure = await read.value.failure

        // Assert
        #expect(handOff.moments == [HandOffReading(label: "test.read", running: ["test.read"], external: [])])
        #expect(settled?.external == ["net.exchange"])
        #expect(failure == nil)
    }

    /// A second `/sync` waiting for the sync class's one slot is parked, not on the network: only the first is an
    /// external wait, and the release when the first completes sends the second.
    @Test func callerWaitingForASlotIsParkedUntilTheReleaseSendsIt() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let token = try SyncToken("s0")
        let syncs = [nil, token].map { since in
            fixture.call("test.sync") { () throws(NetworkFailure) in
                try await fixture.coordinator.send(
                    Sync(since: since, serverTimeout: .seconds(30), profile: .longPoll(serverTimeout: .seconds(30), attempt: 0)),
                    scope: fixture.scope, options: fixture.options())
            }
        }
        let first = await fixture.transport.next()
        await fixture.settle()
        let whileFirstRuns = fixture.time.activity.snapshot

        // Act
        first.respond(status: 200, body: #"{"next_batch":"s1"}"#)
        let second = await fixture.transport.next()
        second.respond(status: 200, body: #"{"next_batch":"s2"}"#)
        var failures: [NetworkFailure?] = []
        for sync in syncs {
            failures.append(await sync.value.failure)
        }

        // Assert
        #expect(whileFirstRuns?.running == [])
        #expect(whileFirstRuns?.external == ["net.exchange"])
        #expect(whileFirstRuns?.parked.filter { $0 == "test.sync" }.count == 2)
        #expect(failures == [nil, nil])
        #expect(fixture.transport.requests.count == 2)
    }

    /// An epoch advance reaches a subscriber parked on `epochAdvances()`, a tracked stream: once the wake settles, the
    /// subscriber has read the advance and nothing is left running.
    @Test func epochAdvanceReachesATrackedSubscriberBeforeTheWakeSettles() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let advances = fixture.coordinator.epochAdvances()
        let seen = Mutex<[EpochAdvance]>([])
        let subscriber = fixture.start("test.epochs") {
            for await advance in advances {
                seen.withLock { $0.append(advance) }
            }
        }

        // Act
        let observed = await following(fixture) { network -> [EpochAdvance] in
            await network.observe(.wake)
            return seen.withLock { $0 }
        }
        subscriber.cancel()
        await subscriber.value

        // Assert
        #expect(observed == [EpochAdvance(epoch: NetworkEpoch.initial.next, cause: .wake)])
    }

    /// A server-facts refresh run inside a tracked task reads its four documents at once, as tracked children of the
    /// caller's activity: when it settles, three are on the wire and `/auth_metadata` or `/versions` waits for the one
    /// slot of the authentication class the other holds; the release sends it.
    @Test func serverFactsRefreshSendsItsReadsConcurrentlyAsTrackedChildren() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let refresh = fixture.start("test.facts") {
            await ServerFactsJob(sender: fixture.coordinator).refresh(account: fixture.account, previous: .neverFetched, trace: .random())
        }

        // Act
        await fixture.settle()
        let onTheWire = fixture.transport.requests.count
        let waiting = fixture.time.activity.snapshot?.external
        for _ in 0..<4 {
            await fixture.transport.next().respond(status: 404, headers: ["Content-Type": "application/json"], body: #"{"errcode":"M_NOT_FOUND"}"#)
        }
        let update = await refresh.value

        // Assert
        #expect(onTheWire == 3)
        #expect(waiting == Array(repeating: "net.exchange", count: 3))
        #expect(fixture.transport.requests.count == 4)
        #expect(update.values == ServerFactValues(versions: .confirmedAbsent, capabilities: .confirmedAbsent, mediaConfig: .confirmedAbsent, authMetadata: .confirmedAbsent))
    }
}

/// The transport backstop behind the coordinator's deadlines (ES 1.3.3): real time on the system clocks, none on a
/// manual clock, whose deadlines only the test moves.
struct BackstopTests {
    /// On a manual clock a request carries no backstop, so only the coordinator's own deadline can end it.
    @Test func requestOnAManualClockCarriesNoBackstop() async throws {
        // Arrange
        let fixture = try CoordinatorFixture(responder: { _ in BackstopTests.capabilities })

        // Act
        _ = try await fixture.coordinator.read(GetCapabilities(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))

        // Assert
        #expect(fixture.transport.requests.map(\.backstop) == [.none])
    }

    /// On the system clocks a standard read carries a backstop 60 s behind its 30 s deadlines, and a computed `/sync`
    /// one 60 s behind its 120 s first-byte deadline.
    @Test func requestOnTheSystemClocksCarriesABackstopBehindItsDeadlines() async throws {
        // Arrange
        let transport = ScriptedTransport(responder: { _ in Self.capabilities })
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: FixedAccounts(homeservers: [account: try HomeserverURL(validating: "https://matrix.fabric.test")]),
                credentials: ScriptedCredentials(), transport: transport, time: .system, spill: .memoryOnly))
        let options = SendOptions(priority: .userInitiated, trace: .random())

        // Act
        _ = try await coordinator.read(GetCapabilities(), scope: .account(account), options: ReadOptions(base: options))
        _ = try await coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: .account(account), options: options)

        // Assert
        #expect(transport.requests.map(\.backstop) == [.after(.seconds(90)), .after(.seconds(180))])
    }

    /// A `/capabilities` answer, which the `/sync` of the second test reads as a raw body too.
    static let capabilities = ScriptedReply.respond(status: 200, headers: [:], body: Array(#"{"capabilities":{}}"#.utf8))
}

/// A sleeper as these tests compare it.
private struct SleeperRow: Equatable {
    /// The sleeping task's label.
    let label: String?
    /// When it wakes.
    let deadline: Duration
}

/// What the calling task saw at each moment the transport received a request: its own label and its activity's busy
/// and external-wait labels then.
private final class HandOffMoment: Sendable {
    /// The readings, in order.
    private let readings = Mutex<[HandOffReading]>([])

    /// Nothing received yet.
    init() {}

    /// Records the calling task's reading now: called by the transport as it receives a request.
    func record() {
        let snapshot = Activity.current.snapshot
        let reading = HandOffReading(label: Activity.currentLabel, running: snapshot?.running ?? [], external: snapshot?.external ?? [])
        readings.withLock { $0.append(reading) }
    }

    /// The readings so far.
    var moments: [HandOffReading] {
        readings.withLock { $0 }
    }
}

/// One moment a transport received a request, as the task that handed it over saw it.
private struct HandOffReading: Equatable {
    /// The handing task's label; `nil` for a task no activity tracks.
    let label: String?
    /// The labels of the busy tracked tasks of its activity.
    let running: [String]
    /// The sources of the external waits of its activity.
    let external: [String]
}
