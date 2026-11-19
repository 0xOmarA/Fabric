import FabricCore
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Drop on a Turn On Encryption held for want of a connection (the lead's decision of 2026-11-17; DC 9.4): it does
/// exactly what Keep Unencrypted does. What was typed while the room was expected encrypted ends not sent and goes only
/// through its own Send…, which says it leaves unencrypted; what is typed afterwards waits for no encryption, only behind
/// what is not sent, as in any unencrypted room; and a Try Again or Send Now from a row drawn before the Drop sends
/// nothing, so no message typed in the belief that it would be encrypted leaves in clear without its person pressing
/// something that says so.
@Suite(.serialized, .scratchDirectory)
struct HeldTurnOnDropTests {
    /// Turn On made offline, a message typed after it, an hour without a connection: both held. Drop: the change is gone,
    /// the room is no longer held, the message is kept unencrypted, and nothing reaches the server, the change included.
    @Test func dropKeepsWhatTheHeldTurnOnHeldNotSent() async throws {
        // Arrange
        let (harness, turnOn, typed, run) = try await Self.heldTurnOnWithAMessage()

        // Act
        let dropped = try await Self.drop(turnOn, in: harness)
        try await run.online()
        await harness.time.advance(by: .seconds(60))
        try await run.settle()
        await run.stop()
        let row = try await harness.outgoing(typed.transaction)
        let held = try await EncryptionChangeFailedTests.isHeld(harness)

        // Assert
        #expect(dropped)
        #expect(!held, "the room is still expected encrypted")
        #expect(harness.server.stateWrites.isEmpty, "the dropped change was sent")
        #expect(harness.server.puts.isEmpty, "a message typed while encryption was expected left: \(harness.server.puts.map(\.eventType))")
        guard case .found(let record) = row else {
            Issue.record("the message is gone")
            return
        }
        #expect(record.phase == .failed(.keptUnencrypted), "\(record.phase)")
    }

    /// After the Drop a message typed in the conversation waits for no encryption: it waits only behind the message
    /// kept unencrypted, in the conversation's order, saying why (C54, as behind any message not sent in any room), and
    /// once that one is deleted it goes at once, in clear.
    @Test func aMessageTypedAfterTheDropWaitsOnlyBehindTheKeptOneThenGoesInClear() async throws {
        // Arrange
        let (harness, turnOn, typed, run) = try await Self.heldTurnOnWithAMessage()
        _ = try await Self.drop(turnOn, in: harness)
        try await run.online()
        try await run.settle()
        let later = try SendHarness.text("typed after the drop")

        // Act
        try await harness.submit(later)
        try await run.settle()
        let waiting = try await harness.repository.items(in: SendHarness.room).first { $0.transaction == later.transaction }
        let putsWhileWaiting = harness.server.puts.count
        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: typed.transaction), lane: .independent)
        try await run.settle()
        await run.stop()

        // Assert
        #expect(waiting?.queue == .behindNotSent, "\(String(describing: waiting?.queue))")
        #expect(putsWhileWaiting == 0)
        #expect(harness.server.puts.map(\.transaction) == [later.transaction], "\(harness.server.puts.map(\.eventType))")
        #expect(harness.server.puts.map(\.eventType) == ["m.room.message"])
    }

    /// The held message's Try Again or Send Now pressed from a row drawn before the Drop (its question never said
    /// unencrypted) sends nothing; its Send…, answered after the Drop, sends it once, in clear.
    @Test func onlySendAfterTheDropSendsAMessageHeldWhileEncryptionWasExpected() async throws {
        // Arrange
        let (harness, turnOn, typed, run) = try await Self.heldTurnOnWithAMessage()
        _ = try await Self.drop(turnOn, in: harness)
        try await run.online()
        try await run.settle()

        // Act
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: typed.transaction), lane: .independent)
        try await run.settle()
        let afterStale = harness.server.puts.count
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: typed.transaction, unencrypted: true), lane: .independent)
        try await run.settle()
        await run.stop()

        // Assert
        #expect(afterStale == 0, "a Try Again without the question sent it")
        #expect(harness.server.puts.map(\.transaction) == [typed.transaction])
        #expect(harness.server.puts.map(\.eventType) == ["m.room.message"])
    }

    /// A message the last check refused in clear while the room was held (`couldNotEncrypt`) is kept unencrypted too, so
    /// its Try Again cannot send it in clear once the room is no longer held.
    @Test func aMessageRefusedInClearIsKeptUnencryptedByTheDrop() async throws {
        // Arrange
        let (harness, turnOn, typed, run) = try await Self.heldTurnOnWithAMessage()
        let control = IntentControl(kinds: harness.kinds)
        let transaction = typed.transaction
        try await harness.write { txn throws(StoreFailure) in
            guard case .found(let record) = try OutgoingRows.record(of: transaction, in: txn) else {
                return
            }
            _ = try control.end(record.intent, because: .localFault, in: &txn)
            try OutgoingRows.setPhase(.failed(.couldNotEncrypt), of: record, in: &txn)
        }

        // Act
        _ = try await Self.drop(turnOn, in: harness)
        try await run.online()
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: typed.transaction), lane: .independent)
        try await run.settle()
        await run.stop()
        let row = try await harness.outgoing(typed.transaction)

        // Assert
        #expect(harness.server.puts.isEmpty)
        guard case .found(let record) = row else {
            Issue.record("the message is gone")
            return
        }
        #expect(record.phase == .failed(.keptUnencrypted), "\(record.phase)")
    }

    /// A harness offline with Turn On and a message typed after it, both an hour old: the change held, the message not
    /// sent; the running path, still offline.
    static func heldTurnOnWithAMessage() async throws -> (SendHarness, IntentID, SendRoomEventCommand, PathRun) {
        let harness = try await SendHarness.make(binding: .bound)
        let turnOn = try await harness.submit(try EncryptionTurnedOnHereTests.turnOn(), lane: .independent)
        let typed = try SendHarness.text("typed while encryption was expected")
        try await harness.submit(typed)
        let run = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()
        let change = try await harness.intent(turnOn)
        #expect(change.isHeld, "the change was not held")
        return (harness, turnOn, typed, run)
    }

    /// Drop on the held change, as the conversation's held-act line does it.
    static func drop(_ change: IntentID, in harness: SendHarness) async throws -> Bool {
        let control = IntentControl(kinds: harness.kinds)
        return try await harness.write { txn throws(StoreFailure) in try FailedEncryptionChange.dropHeldChange(change, control: control, in: &txn) }
    }
}
