import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// How a room send fails for good (DC 12.3, 12.4; `instant_messaging.md` 143 to 147; `event_annotations.md` 84 to 89):
/// the failed phase is written from the intent's terminal reason unless a local step wrote its own, and a server's
/// `M_DUPLICATE_ANNOTATION` on a reaction settles it as done instead of holding the room's lane. The production kinds
/// run in an intent engine on a hand-moved clock over a scripted server; each run stops at the commit that settles
/// the item under test, whichever way it went.
@Suite(.scratchDirectory)
struct SendFailureTests {
    /// The give-up's failure is stored as `{"failure":"noAnswer"}` and read back; a failure this build does not know is
    /// refused rather than read as another.
    @Test func noAnswerFailureRoundTripsAndAnUnknownFailureIsRefused() throws {
        // Arrange
        let stored = String(decoding: SendFailure.noAnswer.jsonValue().encoded(), as: UTF8.self)
        let unknown = try JSONDocument.parse(Array(#"{"failure":"vanished"}"#.utf8))

        // Act
        let read = try SendFailure(json: try JSONDocument.parse(Array(stored.utf8)).root)
        let refused = try? SendFailure(json: unknown.root)

        // Assert
        #expect(stored == #"{"failure":"noAnswer"}"#)
        #expect(read == .noAnswer)
        #expect(SendFailure.of(.gaveUp) == .noAnswer)
        #expect(refused == nil)
    }

    /// A send the server refuses with `403 M_FORBIDDEN` shows the refusal on its row, not "Sending…": the phase is
    /// `failed(.rejected(M_FORBIDDEN))`, the room's send queue reads `failed`, and the not-sent list holds it.
    @Test func rejectedSendWritesFailedPhase() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries)
        let send = try SendHarness.text("refused")
        harness.server.refuse(1, with: .forbidden, status: 403)
        try await harness.submit(send)

        // Act
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: Self.settled(send.transaction))
        let row = try await harness.outgoing(send.transaction)
        let queue = try await harness.read { snapshot throws(StoreFailure) in try Self.sendQueue(of: SendHarness.room, in: snapshot) }
        let failed = try await harness.repository.failedItems().map(\.transaction)

        // Assert
        #expect(Self.phase(of: row) == .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))
        #expect(queue == .failed)
        #expect(failed == [send.transaction])
    }

    /// A failure a local step already wrote is kept: a reply whose pending target was cancelled reads
    /// `failed(.targetGone)` ("You left this conversation"-style reason of its own), not the terminal reason's code.
    @Test func failedPhaseOfALocalStepIsNotOverwritten() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let reply = SendRoomEventCommand(
            room: SendHarness.room, transaction: .generate(), eventType: try EventType("m.room.message"), content: SendHarness.content("reply"),
            kind: .message, target: .pending(try TransactionId("cancelled-before")))
        try await harness.submit(reply)

        // Act
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: Self.settled(reply.transaction))
        let row = try await harness.outgoing(reply.transaction)

        // Assert
        #expect(Self.phase(of: row) == .failed(.targetGone))
        #expect(harness.server.puts.isEmpty)
    }

    /// A reaction the server calls a duplicate (`400 M_DUPLICATE_ANNOTATION`: the user already reacted with the key)
    /// settles as done: its row and intent go, the text queued behind it in the room goes out, and the target's group
    /// never shows the reaction as still on its way.
    @Test func duplicateAnnotationSettlesTheReactionAndFreesTheLane() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let target = try EventId("$target:example.org")
        try await harness.sync([.message(target.rawValue)], edges: try UnreadEdges.first())
        let reaction = try Self.reaction(to: target, key: "👍\u{FE0F}")
        let text = try SendHarness.text("after the reaction")
        harness.server.refuse(1, with: .duplicateAnnotation, status: 400)
        try await harness.submit(reaction)
        try await harness.submit(text)
        let reactionIntent = try await Self.intent(of: reaction.transaction, in: harness)

        // Act
        try await harness.runEngine(on: ManualTimeSource().timeSource) { snapshot throws(StoreFailure) in
            let sent = try Self.isSent(text.transaction, in: snapshot)
            guard !sent else {
                return true
            }
            return try Self.hasFailed(reactionIntent, in: snapshot)
        }
        let reactionRow = try await harness.outgoing(reaction.transaction)
        let reactionHeader = try await harness.intent(reactionIntent)
        let groups = try await harness.read { snapshot throws(StoreFailure) in try RelationsRead.reactions(on: target, in: snapshot) }

        // Assert
        #expect(harness.server.puts.map(\.transaction) == [reaction.transaction, text.transaction])
        #expect(reactionRow == .noRow)
        #expect(reactionHeader == .noRow)
        #expect(groups.allSatisfy { if case .outgoing = $0.own { false } else { true } })
    }

    /// `M_DUPLICATE_ANNOTATION` on anything but an annotation is a refusal like any other: the message fails with the
    /// code, and the room's next message waits behind it (C54).
    @Test func duplicateAnnotationCodeOnANonAnnotationStillFails() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let first = try SendHarness.text("refused")
        let second = try SendHarness.text("waits")
        harness.server.refuse(1, with: .duplicateAnnotation, status: 400)
        try await harness.submit(first)
        try await harness.submit(second)
        let firstIntent = try await Self.intent(of: first.transaction, in: harness)

        // Act
        try await harness.runEngine(on: ManualTimeSource().timeSource) { snapshot throws(StoreFailure) in
            let sent = try Self.isSent(second.transaction, in: snapshot)
            guard !sent else {
                return true
            }
            return try Self.hasFailed(firstIntent, in: snapshot)
        }
        let firstRow = try await harness.outgoing(first.transaction)
        let secondRow = try await harness.outgoing(second.transaction)

        // Assert
        #expect(Self.phase(of: firstRow) == .failed(.rejected(try ErrorCode("M_DUPLICATE_ANNOTATION"))))
        #expect(Self.phase(of: secondRow) == .queued)
        #expect(harness.server.puts.map(\.transaction) == [first.transaction])
    }

    /// An `m.reaction` with `key` on `target`, as the app submits it.
    static func reaction(to target: EventId, key: String) throws -> SendRoomEventCommand {
        let relation = JSONObject(members: [
            JSONObject.Member(key: "rel_type", value: "m.annotation"), JSONObject.Member(key: "event_id", value: .string(target.rawValue)),
            JSONObject.Member(key: "key", value: .string(key)),
        ])
        return SendRoomEventCommand(
            room: SendHarness.room, transaction: .generate(), eventType: try EventType("m.reaction"),
            content: JSONObject(members: [JSONObject.Member(key: "m.relates_to", value: .object(relation))]), kind: .reaction,
            target: .event(target))
    }

    /// The intent of the item `transaction`.
    static func intent(of transaction: TransactionId, in harness: SendHarness) async throws -> IntentID {
        guard case .found(let record) = try await harness.outgoing(transaction) else {
            throw SendHarnessError.timedOut("no outgoing row for \(transaction.rawValue)")
        }
        return record.intent
    }

    /// Whether the item `transaction`'s intent ended (failed, parked, gone) or its row did.
    static func settled(_ transaction: TransactionId) -> @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        { snapshot throws(StoreFailure) in
            guard case .found(let record) = try OutgoingRows.record(of: transaction, in: snapshot) else {
                return true
            }
            guard case .found(let header) = try IntentRecords.header(of: record.intent, in: snapshot) else {
                return true
            }
            switch header.state {
            case .failed, .parked, .succeeded, .cancelled: return true
            case .pending, .awaitingObservation: return false
            }
        }
    }

    /// Whether the item `transaction` was answered by the server (`sent`) or reconciled.
    static func isSent(_ transaction: TransactionId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        switch try OutgoingRows.record(of: transaction, in: snapshot) {
        case .noRow: true
        case .found(let record): if case .sent = record.phase { true } else { false }
        }
    }

    /// Whether `intent` failed.
    static func hasFailed(_ intent: IntentID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .found(let header) = try IntentRecords.header(of: intent, in: snapshot) else {
            return false
        }
        return header.state == .failed
    }

    /// The phase of a row, `nil` without one.
    static func phase(of lookup: OutgoingLookup) -> OutgoingPhase? {
        guard case .found(let record) = lookup else {
            return nil
        }
        return record.phase
    }

    /// The room summary's send-queue state.
    static func sendQueue(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SendQueueState? {
        guard case .summarised(let record) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
            return nil
        }
        return record.sendQueue
    }
}
