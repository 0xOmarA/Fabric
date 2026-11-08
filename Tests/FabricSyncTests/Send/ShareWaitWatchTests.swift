import FabricCore
import FabricE2EE
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// The readiness wait of a send whose `prepareShares` waits (DC 12.4; EI 1.17): it ends on the first commit after the
/// step's own that changed more than outgoing rows, whenever that commit came, or at EI's recheck time. The intents the
/// step issues often record their answers before the engine schedules the send again, so a wait that only saw commits
/// after it began sat until the recheck time (10 s) with its condition already met (`ShareWaitWatches`, CR-W13-136).
/// The send's watch is a latch that keeps no record and ends when the send leaves its waiting share step, with no later
/// step or lease end needed (CR-W13-138): a cancel, an edit or a failure releases it, a wait whose stage or commit it
/// does not match ends it, and every open and readiness wait sweeps the watches of sends no longer pending.
///
/// Each test runs the production `SendRoomEventKind`'s `prepareShares` step on a store whose identity gate is pending,
/// so EI answers `waiting(.gateUnconfirmed)`, and then its readiness wait on the harness's manual clock, which only the
/// test moves, or none (as when the path is unsatisfied and the engine does not start the send again). Watches are
/// counted in the feed's census (`feed.subscribers`) against the count before the step.
@Suite(.scratchDirectory)
struct ShareWaitWatchTests {
    /// Nothing but the step's own commit came: the wait holds with EI's whole recheck time (10 s) on the clock and ends
    /// when the clock reaches it, not at once.
    @Test func aSharesWaitThatSawNoLaterCommitHoldsUntilItsRecheckTime() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .gatePending)
        let kind = SendRoomEventKind(context: harness.context, creator: IntentCreator(kinds: harness.kinds))
        let waiting = try await Self.waitingShares(of: try SendHarness.text("held"), kind: kind, harness: harness)

        // Act
        let wait = Self.startWait(kind, waiting, harness: harness)
        await harness.time.settle()
        let endedBeforeTheRecheck = wait.end.reached
        let bounds = Self.readinessBounds(harness.time)
        await harness.time.advance(by: SendReadiness.shareBound)
        await wait.task.value
        let endedAtTheRecheck = wait.end.reached

        // Assert
        #expect(endedBeforeTheRecheck == false)
        #expect(bounds == [SendReadiness.shareBound])
        #expect(endedAtTheRecheck)
    }

    /// The gate was confirmed after the step's commit and before its wait began, as an issued query's answer lands
    /// before the engine runs the send again: the wait ends at once, with no time passing and no bound left armed.
    @Test func aRelevantCommitBetweenTheSharesStepAndItsWaitEndsTheWaitAtOnce() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .gatePending)
        let kind = SendRoomEventKind(context: harness.context, creator: IntentCreator(kinds: harness.kinds))
        let waiting = try await Self.waitingShares(of: try SendHarness.text("released"), kind: kind, harness: harness)
        let start = harness.time.continuous.now
        try await harness.write { txn throws(StoreFailure) in try IdentityBindingStore.confirmGate(in: &txn) }

        // Act
        let wait = Self.startWait(kind, waiting, harness: harness)
        await harness.time.settle()
        let ended = wait.end.reached
        let bounds = Self.readinessBounds(harness.time)
        await harness.time.advance(by: SendReadiness.shareBound)
        await wait.task.value

        // Assert
        #expect(ended)
        #expect(bounds.isEmpty)
        #expect(wait.end.at == start)
    }

    /// The send's wait never starts (the path went unsatisfied, so the engine does not run it again) and the user cancels
    /// it: the cancel's import ends its watch, and the feed is back at its count before the step.
    @Test func aCancelOfASendWhoseShareWaitNeverStartedEndsItsWatch() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .gatePending)
        let kind = SendRoomEventKind(context: harness.context, creator: IntentCreator(kinds: harness.kinds))
        let baseline = Self.subscribers(harness)
        let waiting = try await Self.waitingShares(of: try SendHarness.text("cancelled"), kind: kind, harness: harness)
        let watched = Self.subscribers(harness)

        // Act
        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: waiting.transaction))

        // Assert
        #expect(watched == baseline + 1)
        #expect(Self.subscribers(harness) == baseline)
        #expect(try await harness.outgoing(waiting.transaction) == .noRow)
    }

    /// The user cancels the send while its share wait runs: the cancel ends the wait at once, with no time passing, and
    /// its watch with it.
    @Test func aCancelDuringAShareWaitEndsTheWaitAndItsWatch() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .gatePending)
        let kind = SendRoomEventKind(context: harness.context, creator: IntentCreator(kinds: harness.kinds))
        let baseline = Self.subscribers(harness)
        let waiting = try await Self.waitingShares(of: try SendHarness.text("cancelled while waiting"), kind: kind, harness: harness)
        let start = harness.time.continuous.now
        let wait = Self.startWait(kind, waiting, harness: harness)
        await harness.time.settle()
        let heldBefore = wait.end.reached

        // Act
        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: waiting.transaction))
        await harness.time.settle()
        let ended = wait.end.reached
        let subscribers = Self.subscribers(harness)
        await harness.time.advance(by: SendReadiness.shareBound)
        await wait.task.value

        // Assert
        #expect(heldBefore == false)
        #expect(ended)
        #expect(wait.end.at == start)
        #expect(subscribers == baseline)
    }

    /// Fifty commits, each of them relevant, arrive while the send's watch is held and its wait has not started: the
    /// watch keeps no record of them, and it is still held.
    @Test func aHeldShareWatchKeepsNoRecordAcrossFiftyCommits() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .gatePending)
        let kind = SendRoomEventKind(context: harness.context, creator: IntentCreator(kinds: harness.kinds))
        let baseline = Self.subscribers(harness)
        _ = try await Self.waitingShares(of: try SendHarness.text("held across commits"), kind: kind, harness: harness)
        let heldBefore = harness.feed.heldRecordCount

        // Act
        for _ in 0..<50 {
            try await harness.write { txn throws(StoreFailure) in
                try txn.execute(SummaryTestTouch.meta, NoBindings(), effect: .changes([.accountData: [.account]]))
            }
        }

        // Assert
        #expect(harness.feed.heldRecordCount == heldBefore)
        #expect(Self.subscribers(harness) == baseline + 1)
    }

    /// After the step, only commits that changed another room's outgoing rows arrive, before the wait and during it: none
    /// ends it, it arms EI's whole recheck time, and it ends when the clock reaches that.
    @Test func aShareWaitHoldsThroughCommitsThatChangedOnlyAnotherRoomsOutgoingRows() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .gatePending)
        let kind = SendRoomEventKind(context: harness.context, creator: IntentCreator(kinds: harness.kinds))
        let waiting = try await Self.waitingShares(of: try SendHarness.text("held by other rooms"), kind: kind, harness: harness)
        let other = try RoomId("!other:example.org")
        try await Self.touchOutgoing(of: other, times: 3, harness: harness)

        // Act
        let wait = Self.startWait(kind, waiting, harness: harness)
        await harness.time.settle()
        try await Self.touchOutgoing(of: other, times: 3, harness: harness)
        await harness.time.settle()
        let endedBeforeTheRecheck = wait.end.reached
        let bounds = Self.readinessBounds(harness.time)
        await harness.time.advance(by: SendReadiness.shareBound)
        await wait.task.value
        let endedAtTheRecheck = wait.end.reached

        // Assert
        #expect(endedBeforeTheRecheck == false)
        #expect(bounds == [SendReadiness.shareBound])
        #expect(endedAtTheRecheck)
    }

    /// The send fails while it waits for its shares (its kind's `failing` runs in the failure's transaction): its watch
    /// ends with no later step.
    @Test func aSendThatFailsWhileItWaitsForSharesEndsItsWatch() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .gatePending)
        let kind = SendRoomEventKind(context: harness.context, creator: IntentCreator(kinds: harness.kinds))
        let baseline = Self.subscribers(harness)
        let waiting = try await Self.waitingShares(of: try SendHarness.text("failed"), kind: kind, harness: harness)
        let watched = Self.subscribers(harness)

        // Act
        _ = try await harness.write { txn throws(StoreFailure) in try kind.failing(waiting, because: .gaveUp, in: &txn) }

        // Assert
        #expect(watched == baseline + 1)
        #expect(Self.subscribers(harness) == baseline)
    }

    /// A send's intent is removed by a path that does not release its watch (engine-side supersession), then another
    /// send's step opens a watch: the open ends the first one, so only the second remains.
    @Test func openingAShareWatchEndsTheWatchOfASendNoLongerPending() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .gatePending)
        let kind = SendRoomEventKind(context: harness.context, creator: IntentCreator(kinds: harness.kinds))
        let baseline = Self.subscribers(harness)
        let first = try SendHarness.text("superseded")
        _ = try await Self.waitingShares(of: first, kind: kind, harness: harness)
        try await Self.removeIntent(of: first.transaction, harness: harness)
        let afterRemoval = Self.subscribers(harness)

        // Act
        _ = try await Self.waitingShares(of: try SendHarness.text("second"), kind: kind, harness: harness)

        // Assert
        #expect(afterRemoval == baseline + 1)
        #expect(Self.subscribers(harness) == baseline + 1)
    }

    /// A send's intent is removed by a path that does not release its watch, then another send's readiness wait runs, at
    /// a step that waits for nothing: the wait ends the first watch.
    @Test func aReadinessWaitEndsTheWatchOfASendNoLongerPending() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .gatePending)
        let kind = SendRoomEventKind(context: harness.context, creator: IntentCreator(kinds: harness.kinds))
        let baseline = Self.subscribers(harness)
        let first = try SendHarness.text("superseded")
        _ = try await Self.waitingShares(of: first, kind: kind, harness: harness)
        try await Self.removeIntent(of: first.transaction, harness: harness)
        let second = try SendHarness.text("second")
        try await harness.submit(second)
        let afterRemoval = Self.subscribers(harness)

        // Act
        await kind.awaitReadiness(for: .checkLimits, Self.fresh(second))

        // Assert
        #expect(afterRemoval == baseline + 1)
        #expect(Self.subscribers(harness) == baseline)
    }

    /// The transaction that ran the step and opened the watch rolls back, so the stage it wrote never commits: the send's
    /// next readiness wait, on its committed stage, ends the watch and returns at once.
    @Test func aWatchWhoseOpeningTransactionDidNotCommitEndsAtTheSendsNextWait() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .gatePending)
        let kind = SendRoomEventKind(context: harness.context, creator: IntentCreator(kinds: harness.kinds))
        let baseline = Self.subscribers(harness)
        let command = try SendHarness.text("rolled back")
        try await harness.submit(command)
        let fresh = Self.fresh(command)
        let rollback = await Self.prepareSharesRolledBack(fresh, kind: kind, harness: harness)
        let watched = Self.subscribers(harness)

        // Act
        await kind.awaitReadiness(for: .prepareShares, fresh)

        // Assert
        #expect(rollback == .rolledBack)
        #expect(watched == baseline + 1)
        #expect(Self.subscribers(harness) == baseline)
    }

    /// Submits `command` and runs `prepareShares` on its payload as the engine does, in one write transaction; the
    /// payload the step leaves, which must be the `sharing` stage of a wait.
    private static func waitingShares(
        of command: SendRoomEventCommand, kind: SendRoomEventKind, harness: SendHarness
    ) async throws -> SendRoomEventPayload {
        try await harness.submit(command)
        let fresh = Self.fresh(command)
        let result = try await harness.write { txn throws(StoreFailure) in try kind.runLocal(.prepareShares, fresh, in: &txn) }
        guard case .next(.prepareShares, let payload) = result, case .sharing = payload.stage else {
            throw ShareWaitTestFailure.notWaiting(String(describing: result))
        }
        return payload
    }

    /// Runs `prepareShares` on `payload` in a write transaction that then throws, so the stage it wrote never commits.
    private static func prepareSharesRolledBack(
        _ payload: SendRoomEventPayload, kind: SendRoomEventKind, harness: SendHarness
    ) async -> StepTransaction {
        do {
            try await harness.write { txn throws(StoreFailure) in
                _ = try kind.runLocal(.prepareShares, payload, in: &txn)
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the test rolls the step back"))
            }
            return .committed
        } catch {
            return .rolledBack
        }
    }

    /// The payload of `command` at its first step.
    private static func fresh(_ command: SendRoomEventCommand) -> SendRoomEventPayload {
        SendRoomEventPayload(
            room: command.room, lane: command.lane, transaction: command.transaction, eventType: command.eventType, target: .none, media: .none, stage: .fresh)
    }

    /// The live subscriptions of the harness's feed, as its census counts them (`feed.subscribers`).
    private static func subscribers(_ harness: SendHarness) -> Int {
        harness.feed.census.snapshot()[.live(CensusName("feed.subscribers"))]
    }

    /// Commits `times` transactions that each change only `room`'s outgoing rows, as another room's sends do.
    private static func touchOutgoing(of room: RoomId, times: Int, harness: SendHarness) async throws {
        for _ in 0..<times {
            try await harness.write { txn throws(StoreFailure) in
                try txn.execute(SummaryTestTouch.meta, NoBindings(), effect: .changes([.outgoing: [.room(room)]]))
            }
        }
    }

    /// Removes the intent of the send of `transaction` as the engine's own paths do, without the queue's release.
    private static func removeIntent(of transaction: TransactionId, harness: SendHarness) async throws {
        guard case .found(let record) = try await harness.outgoing(transaction) else {
            throw ShareWaitTestFailure.notWaiting("no outgoing row")
        }
        let control = IntentControl(kinds: harness.kinds)
        let outcome = try await harness.write { txn throws(StoreFailure) in try control.cancel(record.intent, in: &txn) }
        guard case .cancelled = outcome else {
            throw ShareWaitTestFailure.notWaiting(String(describing: outcome))
        }
    }

    /// Starts the kind's readiness wait for `prepareShares` of `payload` as a tracked root of the harness's clock, which
    /// records when it ended.
    private static func startWait(_ kind: SendRoomEventKind, _ payload: SendRoomEventPayload, harness: SendHarness) -> StartedWait {
        let end = WaitEnd()
        let time = harness.time
        let task = time.activity.root("test.shareWait") {
            await kind.awaitReadiness(for: .prepareShares, payload)
            end.record(time.continuous.now)
        }
        return StartedWait(task: task, end: end)
    }

    /// How far ahead of now each armed readiness bound of `time` wakes.
    private static func readinessBounds(_ time: ManualTimeSource) -> [Duration] {
        let now = time.continuous.now.offset
        return time.sleepers.filter { $0.label == "send.readiness.bound" }.map { $0.deadline - now }
    }
}

/// A readiness wait a test started: its task and when it ended.
private struct StartedWait {
    /// The wait's task.
    let task: Task<Void, Never>
    /// When it ended.
    let end: WaitEnd
}

/// When a started readiness wait ended, as its task records it.
private final class WaitEnd: Sendable {
    /// The clock when it ended; absent while it waits.
    private let instant = Mutex<ManualClock.Instant?>(nil)

    /// Records that the wait ended at `now`.
    func record(_ now: ManualClock.Instant) {
        instant.withLock { $0 = now }
    }

    /// Whether the wait ended.
    var reached: Bool {
        instant.withLock { $0 != nil }
    }

    /// The clock when it ended; absent while it waits.
    var at: ManualClock.Instant? {
        instant.withLock { $0 }
    }
}

/// How a step's write transaction ended.
private enum StepTransaction {
    /// It committed.
    case committed
    /// It threw and rolled back.
    case rolledBack
}

/// Why a share-wait test could not reach its subject.
private enum ShareWaitTestFailure: Error {
    /// `prepareShares` did not leave a waiting send.
    case notWaiting(String)
}
