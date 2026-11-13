import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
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

    /// A send that keeps failing without a network path (twenty times, as a Mac going offline mid-request) never counts
    /// those failures toward the give-up and waits no retry delay: once the path is back the message goes out under its
    /// transaction ID and reads sent. (Were they counted, the clock driven through the room-send backoffs would let the
    /// profile give up after the eighth.)
    @Test func connectionFailuresNeverCountTowardTheGiveUp() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let clock = SteppedClock()
        let send = try SendHarness.text("offline for a while")
        harness.server.failWithoutPath(20)
        try await harness.submit(send)
        let driver = Self.drive(clock)

        // Act
        let phase = try await harness.runEngine(on: clock.timeSource) { snapshot throws(StoreFailure) -> OutgoingPhase? in
            guard case .found(let record) = try OutgoingRows.record(of: send.transaction, in: snapshot) else {
                return nil
            }
            switch record.phase {
            case .sent, .failed, .withdrawn: return record.phase
            case .queued, .waiting, .uploading, .sending, .blocked: return nil
            }
        }
        driver.cancel()

        // Assert
        #expect(phase == .sent(try EventId("$\(send.transaction.rawValue)")))
        #expect(harness.server.pathlessAttempts == 20)
        #expect(harness.server.puts.map(\.transaction) == [send.transaction])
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
