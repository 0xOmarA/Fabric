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
/// after it began sat until the recheck time (10 s) with its condition already met (`ShareWaitWatches`).
///
/// Each test runs the production `SendRoomEventKind`'s `prepareShares` step on a store whose identity gate is pending,
/// so EI answers `waiting(.gateUnconfirmed)`, and then its readiness wait on the harness's manual clock, which only the
/// test moves.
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

    /// Submits `command` and runs `prepareShares` on its payload as the engine does, in one write transaction; the
    /// payload the step leaves, which must be the `sharing` stage of a wait.
    private static func waitingShares(
        of command: SendRoomEventCommand, kind: SendRoomEventKind, harness: SendHarness
    ) async throws -> SendRoomEventPayload {
        try await harness.submit(command)
        let fresh = SendRoomEventPayload(
            room: command.room, lane: command.lane, transaction: command.transaction, eventType: command.eventType, target: .none, media: .none, stage: .fresh)
        let result = try await harness.write { txn throws(StoreFailure) in try kind.runLocal(.prepareShares, fresh, in: &txn) }
        guard case .next(.prepareShares, let payload) = result, case .sharing = payload.stage else {
            throw ShareWaitTestFailure.notWaiting(String(describing: result))
        }
        return payload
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

/// Why a share-wait test could not reach its subject.
private enum ShareWaitTestFailure: Error {
    /// `prepareShares` did not leave a waiting send.
    case notWaiting(String)
}
