import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Editing, cancelling and redacting queued items (DC 12.7): the dividing line is whether request bytes are frozen,
/// read inside the import transaction, never what a process remembers (attack R2-INTEGRITY-09).
@Suite(.scratchDirectory)
struct QueueControlTests {
    /// An edit of an item with no frozen bytes rewrites its content in place: no `m.replace` intent exists and the one
    /// request carries the edited text.
    @Test func editOfQueuedItemRewritesContentAndSendsNoReplacement() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let send = try SendHarness.text("first draft")
        try await harness.submit(send)

        // Act
        try await harness.submit(EditOutgoingCommand(room: SendHarness.room, item: send.transaction, content: SendHarness.content("final"), replacement: .generate()))
        let edited = try await harness.content(send.transaction)
        let intents = try await harness.intents()
        try await harness.runEngine(until: "the send is recorded") { !harness.server.puts.isEmpty }

        // Assert
        #expect(edited == SendHarness.content("final"))
        #expect(intents == ["sync.sendRoomEvent:1"])
        #expect(harness.server.puts.map(\.body) == [SendHarness.content("final").jsonValue().encoded()])
    }

    /// An edit of an item whose bytes are frozen (its `PUT` is in flight) leaves those bytes alone and queues an
    /// `m.replace` that waits for the original; the replacement names the original's event once it is known.
    @Test func editOfFrozenItemQueuesReplacementAfterTheOriginal() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let send = try SendHarness.text("frozen")
        let replacement = TransactionId.generate()
        harness.server.hold()

        // Act
        let bodies = try await harness.withEngine { () async throws -> [JSONValue] in
            try await harness.submit(send)
            try await harness.until("the original's PUT is in flight") { harness.server.held == 1 }
            try await harness.submit(EditOutgoingCommand(room: SendHarness.room, item: send.transaction, content: SendHarness.content("edited"), replacement: replacement))
            harness.server.release()
            try await harness.until("both requests went out") { harness.server.puts.count == 2 }
            return try harness.server.puts.map { try JSONDocument.parse($0.body).root.value() }
        }

        // Assert
        #expect(harness.server.puts.map(\.transaction) == [send.transaction, replacement])
        #expect(bodies.first == .object(SendHarness.content("frozen")))
        #expect(bodies.last == ["msgtype": "m.text", "body": "* edited", "m.new_content": .object(SendHarness.content("edited")),
            "m.relates_to": ["rel_type": "m.replace", "event_id": .string("$\(send.transaction.rawValue)")]])
    }

    /// A cancel of an item with no frozen bytes deletes its intent and its row; nothing is ever sent.
    @Test func cancelOfQueuedItemDeletesIntentAndRow() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let send = try SendHarness.text("never mind")
        try await harness.submit(send)

        // Act
        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: send.transaction))
        let row = try await harness.outgoing(send.transaction)
        let intents = try await harness.intents()

        // Assert
        #expect(row == .noRow)
        #expect(intents.isEmpty)
        #expect(harness.server.puts.isEmpty)
    }

    /// A message the server refused for good can be dismissed although its bytes were frozen: the refusal delivered
    /// nothing, so its intent and row go and the message behind it is sent.
    @Test func cancelOfRefusedItemDismissesItAndUnblocksTheRoom() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.refuse(1, with: .forbidden, status: 403)
        let refused = try SendHarness.text("refused")
        let behind = try SendHarness.text("behind")
        try await harness.submit(refused)
        try await harness.submit(behind)
        try await harness.runEngine(until: "the head fails") {
            try await harness.repository.failedItems().contains { $0.transaction == refused.transaction }
        }

        // Act
        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: refused.transaction))
        let row = try await harness.outgoing(refused.transaction)
        try await harness.runEngine(until: "the next message is sent") { harness.server.puts.count == 2 }

        // Assert
        #expect(row == .noRow)
        #expect(harness.server.puts.map(\.transaction) == [refused.transaction, behind.transaction])
    }

    /// Redacting an item that has no frozen bytes cancels it instead: no redaction intent is created and the item's
    /// row is gone.
    @Test func redactOfQueuedItemCancelsWithoutRedaction() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let send = try SendHarness.text("oops")
        try await harness.submit(send)

        // Act
        try await harness.submit(RedactCommand(room: SendHarness.room, target: .pending(send.transaction), reason: .none, transaction: .generate()))
        let row = try await harness.outgoing(send.transaction)
        let intents = try await harness.intents()

        // Assert
        #expect(row == .noRow)
        #expect(intents.isEmpty)
    }

    /// Redacting a sent item queues `sync.redact` on the room's lane for the event the server returned, with the
    /// redaction's own row.
    @Test func redactOfSentItemQueuesRedactionOfItsEvent() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let send = try SendHarness.text("sent")
        try await harness.submit(send)
        try await harness.runEngine(until: "the send is recorded") { !harness.server.puts.isEmpty }
        let redaction = TransactionId.generate()

        // Act
        try await harness.submit(RedactCommand(room: SendHarness.room, target: .pending(send.transaction), reason: .stated("typo"), transaction: redaction))
        let row = try await harness.outgoing(redaction)
        let intents = try await harness.intents()

        // Assert
        guard case .found(let record) = row else {
            Issue.record("the redaction has no row")
            return
        }
        #expect(record.kind == .redaction)
        #expect(record.target == .event(try EventId("$\(send.transaction.rawValue)")))
        #expect(intents == ["sync.redact:1"])
    }
}
