import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The room's send queue over a scripted homeserver (DC 12.2 to 12.4): one ordered queue per room, a failed head
/// that blocks the room until the user acts, and the size check before any request.
@Suite(.scratchDirectory)
struct SendQueueTests {
    /// Three queued messages go out once each, in queue order, each under its own transaction ID, and their rows show
    /// the event the server returned.
    @Test func queuedSendsGoOutOnceInLaneOrderWithTheirTransactionIds() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let sends = try ["one", "two", "three"].map { try SendHarness.text($0) }
        for send in sends {
            try await harness.submit(send)
        }

        // Act
        try await harness.runEngine(until: "every send is recorded") {
            for send in sends {
                guard case .found(let record) = try await harness.outgoing(send.transaction), case .sent = record.phase else {
                    return false
                }
            }
            return true
        }
        var phases: [OutgoingPhase] = []
        for send in sends {
            if case .found(let record) = try await harness.outgoing(send.transaction) {
                phases.append(record.phase)
            }
        }

        // Assert
        #expect(harness.server.puts.map(\.transaction) == sends.map(\.transaction))
        #expect(phases == (try sends.map { .sent(try EventId("$\($0.transaction.rawValue)")) }))
    }

    /// A content above the 65,536 bytes of an event is blocked in `prepare`: the row shows the size, the intent
    /// fails, and nothing reaches the server.
    @Test func contentAboveTheEventLimitIsBlockedBeforeAnyRequest() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let send = try SendHarness.text(String(repeating: "x", count: 70_000))
        try await harness.submit(send)

        // Act
        try await harness.runEngine(until: "the send is blocked") {
            guard case .found(let record) = try await harness.outgoing(send.transaction), case .blocked = record.phase else {
                return false
            }
            return true
        }
        let record = try await harness.outgoing(send.transaction)
        let intents = try await harness.intents()

        // Assert
        guard case .found(let row) = record, case .blocked(.contentTooLarge(let bytes)) = row.phase else {
            Issue.record("the send was not blocked for its size: \(record)")
            return
        }
        #expect(bytes > 65_536)
        #expect(intents == ["sync.sendRoomEvent:5"])
        #expect(harness.server.puts.isEmpty)
    }

    /// A refused head stays failed at the head of the room's queue and the message behind it waits; after the user's
    /// retry both go out, in order (C54).
    @Test func failedHeadBlocksTheRoomUntilRetried() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.refuse(1, with: .forbidden, status: 403)
        let head = try SendHarness.text("head")
        let behind = try SendHarness.text("behind")
        try await harness.submit(head)
        try await harness.submit(behind)
        try await harness.runEngine(until: "the head fails") {
            try await harness.repository.items(in: SendHarness.room).first?.queue == .failed(.rejected(try ErrorCode("M_FORBIDDEN")))
        }
        let blocked = harness.server.puts.map(\.transaction)

        // Act
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: head.transaction))
        try await harness.runEngine(until: "both are recorded") {
            guard case .found(let record) = try await harness.outgoing(behind.transaction), case .sent = record.phase else {
                return false
            }
            return true
        }

        // Assert
        #expect(blocked == [head.transaction])
        #expect(harness.server.puts.map(\.transaction) == [head.transaction, head.transaction, behind.transaction])
        #expect(Set(harness.server.puts.prefix(2).map(\.body)).count == 1)
    }
}
