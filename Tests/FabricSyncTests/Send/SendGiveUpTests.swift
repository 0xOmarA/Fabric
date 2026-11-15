import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Synchronization
import Testing

/// Room sends against a server that keeps failing (`instant_messaging.md` 143 to 147: retry with exponential backoff
/// for at most about five minutes, then mark the message unsent; the user may send it again): the production send kind
/// in an intent engine whose retry delays run on a clock the test moves only once the engine went to sleep, over a
/// scripted server answering `502`.
@Suite(.scratchDirectory)
struct SendGiveUpTests {
    /// After the eighth `502` the room-send profile gives up: the intent fails `gaveUp`, the item reads
    /// `failed(.noAnswer)`, the room's send queue reads `failed` and the not-sent list holds it; the engine waited exactly
    /// the profile's backoffs (2 + 4 + 8 + 16 + 32 + 60 + 60 s) and sent nothing more.
    @Test func transientlyFailingSendBecomesNotDeliveredAfterGiveUp() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries)
        let clock = SteppedClock()
        let send = try SendHarness.text("unanswered")
        harness.server.failTransiently(100)
        try await harness.submit(send)
        let driver = Self.drive(clock)

        // Act
        let read = try await harness.runEngine(on: clock.timeSource) { snapshot throws(StoreFailure) -> GiveUpRead? in
            try Self.giveUp(of: send.transaction, server: harness.server, in: snapshot)
        }
        driver.cancel()
        let unsent = try await harness.repository.failedItems().map(\.transaction)

        // Assert
        #expect(read.phase == .failed(.noAnswer))
        #expect(read.terminal == .known(.gaveUp))
        #expect(read.sendQueue == .failed)
        #expect(harness.server.puts.map(\.transaction) == Array(repeating: send.transaction, count: 8))
        #expect(unsent == [send.transaction])
    }

    /// Retrying the given-up item (`sync.retryOutgoing`, Try Again) sends it again under the same transaction ID with the
    /// same bytes (backbone 4.5) once the server recovers, and it reads sent.
    @Test func retryAfterGiveUpResendsTheSameTransaction() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let clock = SteppedClock()
        let send = try SendHarness.text("tried again")
        harness.server.failTransiently(8)
        try await harness.submit(send)
        let driver = Self.drive(clock)
        _ = try await harness.runEngine(on: clock.timeSource) { snapshot throws(StoreFailure) -> GiveUpRead? in
            try Self.giveUp(of: send.transaction, server: harness.server, in: snapshot)
        }
        driver.cancel()

        // Act
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: send.transaction), lane: .independent)
        let phase = try await harness.runEngine(on: clock.timeSource) { snapshot throws(StoreFailure) -> OutgoingPhase? in
            guard case .found(let record) = try OutgoingRows.record(of: send.transaction, in: snapshot) else {
                return nil
            }
            switch record.phase {
            case .sent, .failed, .withdrawn: return record.phase
            case .queued, .waiting, .uploading, .sending, .blocked:
                let stillFailed = try SendFailureTests.hasFailed(record.intent, in: snapshot)
                return stillFailed ? record.phase : nil
            }
        }

        // Assert
        #expect(phase == .sent(try EventId("$\(send.transaction.rawValue)")))
        #expect(harness.server.puts.map(\.transaction) == Array(repeating: send.transaction, count: 9))
        #expect(Set(harness.server.puts.map(\.body)).count == 1)
    }

    /// A send whose connection keeps failing while the Mac's path stays satisfied (twenty times, as a server that refuses
    /// connections or a Mac losing its network before the path monitor notices) never counts those failures toward the
    /// give-up, and waits the room-send profile's backoff before each next try, growing with each failure in a row (2, 4,
    /// 8, 16, 32 s, then 60 s each), never trying again at once (backbone 4.6 `waitForConnectivity`). The first request
    /// that connects is answered `502`, the first counted failure, so it is retried after the first backoff; then the
    /// message goes out under its transaction ID and reads sent. (Were the connection failures counted, that `502` would
    /// find the profile's eight attempts spent and the item would read failed; were they retried at once, no delay would
    /// be waited.)
    ///
    /// The driver moves the clock past whatever delay the engine sleeps for and records it, twenty-one times at most:
    /// an engine that sleeps once more ends the run with the item still pending, so a broken guarantee fails the
    /// assertions and never leaves the test waiting.
    @Test func connectionFailuresNeverCountTowardTheGiveUp() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let clock = SteppedClock()
        let send = try SendHarness.text("offline for a while")
        let failures = 20
        harness.server.failWithoutPath(failures)
        harness.server.failTransiently(1)
        try await harness.submit(send)
        let backoffs = try (1...failures).map { ordinal throws -> Duration in
            RetryPolicy.backoff(profile: .roomSend, attempt: try RetryAttempt(ordinal), jitter: .none)
        }
        let afterThe502 = RetryPolicy.backoff(profile: .roomSend, attempt: .first, jitter: .none)
        let driver = ClockDriver.through(clock, budget: failures + 1) {
            _ = try? await harness.write { _ throws(StoreFailure) in }
        }

        // Act
        let end = try await harness.runEngine(on: clock.timeSource) { snapshot throws(StoreFailure) -> ConnectionRunEnd? in
            let lookup = try OutgoingRows.record(of: send.transaction, in: snapshot)
            if case .found(let record) = lookup {
                switch record.phase {
                case .sent, .failed, .withdrawn: return .ended(record.phase)
                case .queued, .waiting, .uploading, .sending, .blocked: break
                }
            }
            guard driver.overran else {
                return nil
            }
            guard case .found(let record) = lookup else {
                return .stillWaiting(nil)
            }
            return .stillWaiting(record.phase)
        }
        let waited = await driver.stop()

        // Assert
        #expect(end == .ended(.sent(try EventId("$\(send.transaction.rawValue)"))))
        #expect(waited == backoffs + [afterThe502])
        #expect(harness.server.pathlessAttempts == failures)
        #expect(harness.server.puts.map(\.transaction) == [send.transaction, send.transaction])
        #expect(clock.parkedLeads.isEmpty)
    }

    /// Moves `clock` past each retry delay of the room-send profile once the engine went to sleep for it, for the
    /// profile's seven retries and one more, which a send that never gives up would wait for.
    static func drive(_ clock: SteppedClock) -> Task<Void, Never> {
        Task {
            for ordinal in 1...8 {
                guard let attempt = try? RetryAttempt(ordinal) else {
                    return
                }
                let delay = RetryPolicy.backoff(profile: .roomSend, attempt: attempt, jitter: .none)
                await clock.waitForSleeper(ahead: delay)
                guard !Task.isCancelled else {
                    return
                }
                clock.advance(by: delay)
            }
        }
    }

    /// The item `transaction` once its intent failed or ended, or once the server received a ninth `PUT` (a send that
    /// never gave up), with its phase, its intent's terminal reason and the room's send queue.
    static func giveUp(of transaction: TransactionId, server: ScriptedSendServer, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> GiveUpRead?
    {
        guard case .found(let record) = try OutgoingRows.record(of: transaction, in: snapshot) else {
            return nil
        }
        let terminal: ReasonColumn<TerminalReason>
        switch try IntentRecords.header(of: record.intent, in: snapshot) {
        case .noRow: terminal = .absent
        case .found(let header) where header.state == .failed || server.puts.count > 8: terminal = header.terminalReason
        case .found: return nil
        }
        return GiveUpRead(phase: record.phase, terminal: terminal, sendQueue: try SendFailureTests.sendQueue(of: SendHarness.room, in: snapshot))
    }
}

/// What a give-up left in the store.
struct GiveUpRead: Sendable {
    /// The item's phase.
    let phase: OutgoingPhase
    /// Its intent's terminal reason.
    let terminal: ReasonColumn<TerminalReason>
    /// The room's send queue.
    let sendQueue: SendQueueState?
}

/// How a run of a send whose connection keeps failing ended.
enum ConnectionRunEnd: Sendable, Equatable {
    /// The item reached this phase for good.
    case ended(OutgoingPhase)
    /// The engine slept once more than the driver moves the clock for, with the item in this phase (`nil`: no row).
    case stillWaiting(OutgoingPhase?)
}

/// Moves a `SteppedClock` past each delay the engine sleeps for, nearest first, up to `budget` delays, and records them.
/// When the engine sleeps once more, the driver marks the run overrun and calls `nudge`, which commits to the store, so
/// a run that reads the store on every commit reads again, sees `overran` and ends.
struct ClockDriver: Sendable {
    /// The task moving the clock, answering the delays it moved past.
    let task: Task<[Duration], Never>
    /// Whether the engine slept once more than the budget.
    private let overrun: OverrunFlag

    /// Whether the engine slept once more than the budget.
    var overran: Bool {
        overrun.isSet
    }

    /// Starts moving `clock` past up to `budget` delays.
    static func through(_ clock: SteppedClock, budget: Int, nudge: @escaping @Sendable () async -> Void) -> ClockDriver {
        let overrun = OverrunFlag()
        let task = Task { () -> [Duration] in
            var waited: [Duration] = []
            while let lead = await clock.nearestSleeperLead() {
                guard waited.count < budget else {
                    overrun.set()
                    await nudge()
                    return waited
                }
                waited.append(lead)
                clock.advance(by: lead)
            }
            return waited
        }
        return ClockDriver(task: task, overrun: overrun)
    }

    /// Stops the driver and answers the delays it moved past.
    func stop() async -> [Duration] {
        task.cancel()
        return await task.value
    }
}

/// Whether a `ClockDriver`'s engine slept once more than its budget, shared between the driver's task and the run's reads.
final class OverrunFlag: Sendable {
    /// The flag.
    private let state = Mutex(false)

    /// Whether it is set.
    var isSet: Bool {
        state.withLock { $0 }
    }

    /// Sets it.
    func set() {
        state.withLock { $0 = true }
    }
}
