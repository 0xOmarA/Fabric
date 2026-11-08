import FabricAPI
import FabricCore
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Synchronization
import Testing

/// The owner's restriction release (client-server API "Account locking", "Account suspension"; EI 1.11; CR-W0-17,
/// CR-W0-18) over a real account store, a running intent engine, a scripted homeserver that refuses every send while
/// the account is suspended, and a manual time source: the loop probes with the oldest restricted park when the
/// lease starts, then once per maintenance interval after the previous probe began and never sooner, never probes with a
/// younger park, and releases every other park once a probe goes through; a lift the account's watch saw releases
/// every park at once and leaves the probe deadline where it was.
///
/// Every wait is an event: the source's quiescence (the loop and the engine run as its tracked tasks), the engine's
/// handles of the first parks and, once a release reopened the parks, the rows disappearing at the writer's commits.
/// The clocks move only when the test advances them.
@Suite(.serialized, .scratchDirectory)
struct RestrictionReleaseLoopTests {
    /// The probe interval: the maintenance profile's cap, an hour.
    static let interval = RetryProfile.maintenance.cap

    /// Two sends refused and parked. The lease's first probe reopens only the older one, which is refused again; an
    /// advance of a second less than an interval wakes nothing; the rest of the interval brings exactly one more
    /// probe, again with the older send and its original transaction ID, and the next probe is a full interval away. After the server lifts the suspension, the next
    /// interval's probe goes through and releases the younger send: each reaches the server once more over its own
    /// transaction ID, and nothing stays parked.
    @Test func probesAtTheLeaseStartThenOncePerIntervalUntilAProbeGoesThrough() async throws {
        try await ReleaseRig.with { rig in
            // Arrange
            let parked = try await rig.parkTwo()
            rig.startLoop()
            await rig.time.settle()
            let afterStart = await rig.server.attempts

            // Act
            await rig.time.advance(by: Self.interval - .seconds(1))
            let sleepersShortOfTheInterval = rig.time.sleeperCount
            let attemptsShortOfTheInterval = await rig.server.attempts
            await rig.time.advance(by: .seconds(1))
            let afterOneInterval = await rig.server.attempts
            let leadAfterOneInterval = rig.time.nextDeadline?.after
            await rig.server.lift()
            await rig.time.advance(by: Self.interval)
            try await rig.waitUntilGone([parked.older, parked.younger])
            let afterLift = await rig.server.attempts
            let delivered = await rig.server.delivered

            // Assert
            let older = parked.older.payload.txnId.rawValue
            let younger = parked.younger.payload.txnId.rawValue
            #expect(afterStart == [older, younger, older])
            #expect(sleepersShortOfTheInterval == 1)
            #expect(attemptsShortOfTheInterval == afterStart)
            #expect(afterOneInterval == [older, younger, older, older])
            #expect(leadAfterOneInterval == Self.interval)
            #expect(afterLift == [older, younger, older, older, older, younger])
            #expect(delivered == [older, younger])
            #expect(try await rig.header(of: parked.older) == .noRow)
            #expect(try await rig.header(of: parked.younger) == .noRow)
            #expect(rig.watch.lifts.generation == 1)
        }
    }

    /// With the suspension lifted at the server, a lift the account's watch proves (a refused kind answered again)
    /// releases both parks at once, half an interval into the lease, without another probe; the loop then sleeps until
    /// the same probe deadline, half an interval ahead, rather than a full interval from the release.
    @Test func watchedLiftReleasesEveryParkAtOnceAndKeepsTheProbeDeadline() async throws {
        try await ReleaseRig.with { rig in
            // Arrange
            let parked = try await rig.parkTwo()
            rig.startLoop()
            await rig.time.settle()
            let deadlinesAtStart = rig.time.continuous.sleepers.map(\.deadline)
            await rig.time.advance(by: Self.interval / 2)
            await rig.server.lift()
            let kind = AccountRequestKind(of: SendMessage(roomId: ReleaseRig.olderRoom, eventType: ReleaseRig.message, txnId: .generate(), content: JSONObject()))
            rig.watch.refused(.suspended, reason: nil, kind: kind)
            let retry = rig.watch.begin()

            // Act
            rig.watch.answered(kind, began: retry)
            await rig.time.settle()
            try await rig.waitUntilGone([parked.older, parked.younger])
            let attempts = await rig.server.attempts
            let delivered = await rig.server.delivered
            let deadlinesAfterRelease = rig.time.continuous.sleepers.map(\.deadline)
            let leadAfterRelease = rig.time.nextDeadline?.after

            // Assert
            let older = parked.older.payload.txnId.rawValue
            let younger = parked.younger.payload.txnId.rawValue
            #expect(try await rig.header(of: parked.older) == .noRow)
            #expect(try await rig.header(of: parked.younger) == .noRow)
            #expect(Array(attempts.prefix(3)) == [older, younger, older])
            #expect(attempts.filter { $0 == older }.count == 3)
            #expect(attempts.filter { $0 == younger }.count == 2)
            #expect(delivered.sorted() == [older, younger].sorted())
            #expect(deadlinesAtStart == [Self.interval])
            #expect(deadlinesAfterRelease == [Self.interval])
            #expect(leadAfterRelease == Self.interval / 2)
            #expect(rig.watch.current == .unrestricted)
        }
    }
}

/// A real account store with its writer, readers and feed, an intent engine over it running `ProbedSendKind` against
/// a `SuspendingServer`, the account's restriction watch and a manual time source; the engine and the release loop run
/// as tracked tasks of the source, which the rig cancels at the end.
private final class ReleaseRig: Sendable {
    /// The room of the older send.
    static let olderRoom = try! RoomId("!older:fabric.test")
    /// The room of the younger send.
    static let youngerRoom = try! RoomId("!younger:fabric.test")
    /// The text message event type.
    static let message = try! EventType("m.room.message")

    /// The clocks the loop and the engine read, and the activity they run in.
    let time = ManualTimeSource()
    /// The server.
    let server = SuspendingServer()
    /// The writer's feed.
    let feed = ChangeFeed()
    /// The account's restriction as its requests show it.
    let watch: AccountRestrictionWatch
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// The engine.
    let engine: IntentEngine
    /// The engine's and the loop's tasks.
    private let tasks = Mutex<[Task<Void, Never>]>([])

    /// A rig over a fresh store.
    private init() async throws {
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        watch = AccountRestrictionWatch(account: account)
        let store = StoreLocation(root: FabricPaths(root: try TestScratch.newFolder(named: "release")), account: account)
        let modules = try AccountComposition.accountModules()
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let keys = FixtureSealingKey()
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: feed)
        readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
        var kinds = IntentKindRegistry()
        try kinds.register(ProbedSendKind(server: server))
        self.kinds = kinds
        engine = IntentEngine(
            writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource, jitter: .none)
        let engine = engine
        tasks.withLock { $0.append(time.activity.root("test.engine") { _ = try? await engine.run() }) }
    }

    /// Runs `body` with a fresh rig, then stops the engine and the loop and releases the writer.
    static func with(_ body: (ReleaseRig) async throws -> Void) async throws {
        let rig = try await ReleaseRig()
        do {
            try await body(rig)
        } catch {
            await rig.stop()
            throw error
        }
        await rig.stop()
    }

    /// Inserts a send into the older room and, once the suspended server refused it and it parked `accountRestricted`,
    /// one into the younger room, which parks the same way; so the server saw the older send first.
    func parkTwo() async throws -> ParkedProbeSends {
        let older = Self.send(in: Self.olderRoom)
        let younger = Self.send(in: Self.youngerRoom)
        try await insert(older)
        let olderPark = await engine.handle(for: older.id).outcome()
        try await insert(younger)
        let youngerPark = await engine.handle(for: younger.id).outcome()
        #expect(olderPark == .parked(.accountRestricted))
        #expect(youngerPark == .parked(.accountRestricted))
        return ParkedProbeSends(older: older, younger: younger)
    }

    /// Starts the release loop as the owner's work loops do.
    func startLoop() {
        let source = time.timeSource
        let loop = RestrictionReleaseLoop(
            probe: RestrictionProbe(
                writer: writer, readers: readers, feed: feed, kinds: kinds, context: .withoutAttention, time: source),
            watch: watch, time: source)
        let liveness = LivenessReporter(loop: RestrictionReleaseLoop.name)
        tasks.withLock { $0.append(time.activity.root("test.releaseLoop") { _ = try? await loop.run(liveness: liveness) }) }
    }

    /// Returns once none of `sends` has a row any longer, reading their rows again at every commit of the writer's
    /// feed: a reopened send the server answers ends succeeded, and its row is deleted in the recording transaction.
    /// It waits on what the release causes in the store, never on an engine handle, which a park the engine has not
    /// absorbed yet could resolve with the earlier outcome; the runner's no-progress watchdog bounds the wait.
    func waitUntilGone(_ sends: [NewIntent<ProbedSendKind>]) async throws {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while try await !allGone(sends) {
            guard await wakeups.next() != nil else {
                return
            }
            _ = subscription.drain()
        }
    }

    /// Whether none of `sends` has a row.
    private func allGone(_ sends: [NewIntent<ProbedSendKind>]) async throws -> Bool {
        for send in sends {
            guard try await header(of: send) == .noRow else {
                return false
            }
        }
        return true
    }

    /// The row of `send`'s intent.
    func header(of send: NewIntent<ProbedSendKind>) async throws -> IntentLookup<IntentHeader> {
        let id = send.id
        return try await readers.read { snapshot throws(StoreFailure) in try IntentRecords.header(of: id, in: snapshot) }.value
    }

    /// Cancels the loop and the engine, waits for both and releases the writer.
    func stop() async {
        let running = tasks.withLock { $0 }
        running.forEach { $0.cancel() }
        for task in running {
            await task.value
        }
        await writer.release()
    }

    /// Inserts `send` in its own transaction.
    private func insert(_ send: NewIntent<ProbedSendKind>) async throws {
        let creator = IntentCreator(kinds: kinds)
        let now = time.timeSource.continuousNow
        _ = try await writer.write(.commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
            txn throws(StoreFailure) in try creator.insert(send, in: &txn)
        }.value
    }

    /// A new send into `room` with a fresh transaction ID.
    private static func send(in room: RoomId) -> NewIntent<ProbedSendKind> {
        NewIntent<ProbedSendKind>(
            id: IntentID.random(), payload: ProbedSendPayload(room: room, txnId: .generate()),
            key: IdempotencyKey(kind: ProbedSendKind.id, naturalText: UUID().uuidString), source: .internalWork, dependencies: [],
            trace: TraceID.random())
    }
}

/// Two sends parked `accountRestricted`, in their creation order.
private struct ParkedProbeSends {
    /// The one created first, which a probe reopens.
    let older: NewIntent<ProbedSendKind>
    /// The one created second.
    let younger: NewIntent<ProbedSendKind>
}

/// A homeserver that refuses every send of a suspended account, as the spec's `M_USER_SUSPENDED` reaches a kind, until
/// the test lifts the suspension; it records every attempt's transaction ID and delivers each one once.
private actor SuspendingServer {
    /// Whether the account is suspended.
    private var standing = SuspensionStanding.suspended
    /// The transaction ID of every send, refused or answered, in arrival order.
    private(set) var attempts: [String] = []
    /// The transaction IDs delivered, once each, in delivery order.
    private(set) var delivered: [String] = []

    /// Lifts the suspension.
    func lift() {
        standing = .lifted
    }

    /// `PUT /send/{txnId}`: refused while suspended, otherwise delivered once per transaction ID.
    func send(txnId: String) throws(RemoteFailure) -> String {
        attempts.append(txnId)
        switch standing {
        case .suspended:
            throw .needsUser(.accountRestricted)
        case .lifted:
            if !delivered.contains(txnId) {
                delivered.append(txnId)
            }
            return "$event-\(txnId)"
        }
    }
}

/// Whether the scripted server suspends the account.
private enum SuspensionStanding {
    /// Every send is refused.
    case suspended
    /// Sends are delivered.
    case lifted
}

/// A room send with one remote step whose response proves the effect: what the release reopens and probes with.
private struct ProbedSendKind: IntentKind {
    /// `test.probedSend`.
    static let id = IntentKindID("test.probedSend")
    /// Room sends are user-visible.
    static let profile = RetryProfile.userVisible
    /// The one step.
    static let initialStep = ProbedSendStep.transmit
    /// It never parks on the user; a restriction is not the user's to answer.
    static let userParking = UserParking.never
    /// Room lanes only.
    static let permittedLanes: Set<LaneKind> = [.room]
    /// One payload version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The server.
    let server: SuspendingServer

    /// Remote and idempotent.
    func placement(of step: ProbedSendStep) -> StepPlacement {
        .remote(.idempotent, .response)
    }

    /// The room's lane.
    func lane(for payload: ProbedSendPayload) -> Lane {
        .serial(.room(payload.room))
    }

    /// No local step.
    func runLocal(_ step: ProbedSendStep, _ payload: ProbedSendPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<ProbedSendStep, ProbedSendPayload>
    {
        .failed(.localFault)
    }

    /// One `PUT` with the transaction ID.
    func runRemote(_ step: ProbedSendStep, _ payload: ProbedSendPayload, trace: TraceID) async throws(RemoteFailure) -> String {
        try await server.send(txnId: payload.txnId.rawValue)
    }

    /// The event ID proves the effect.
    func record(_ step: ProbedSendStep, _ response: String, _ payload: ProbedSendPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<ProbedSendStep, ProbedSendPayload>
    {
        .succeeded
    }

    /// Every rejection is a failure.
    func interpret(_ rejection: ErrorCode, at step: ProbedSendStep) -> RejectionMeaning {
        .failure
    }

    /// Verified by the response only.
    func verify(_ step: ProbedSendStep, _ payload: ProbedSendPayload, trace: TraceID) async -> VerificationOutcome<String> {
        .indeterminate(.localFault)
    }

    /// Not observed.
    func isObserved(_ step: ProbedSendStep, _ payload: ProbedSendPayload, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ObservationState
    {
        .notYet
    }

    /// The same transaction ID again.
    func resumption(of step: ProbedSendStep) -> Resumption<ProbedSendStep> {
        .resendCommittedBytes
    }
}

/// The step of `ProbedSendKind`.
private enum ProbedSendStep: String, IntentStep {
    /// Send the event.
    case transmit
}

/// The payload of `ProbedSendKind`.
private struct ProbedSendPayload: IntentPayload {
    /// The room.
    let room: RoomId
    /// The transaction ID, generated once.
    let txnId: TransactionId

    /// A payload from its parts.
    init(room: RoomId, txnId: TransactionId) {
        self.room = room
        self.txnId = txnId
    }

    /// Decodes `{room, txnId}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        txnId = try json.decode(TransactionId.self, at: "txnId")
    }

    /// Encodes `{room, txnId}`.
    func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "txnId": txnId.jsonValue()]
    }
}
