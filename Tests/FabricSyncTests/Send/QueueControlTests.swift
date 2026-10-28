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

    /// Sends one text and runs the engine until the server answered it; returns its transaction ID.
    private static func sentItem(in harness: SendHarness) async throws -> TransactionId {
        let send = try SendHarness.text("sent")
        try await harness.submit(send)
        try await harness.runEngine(until: "the send is recorded") { try await harness.intents().isEmpty }
        return send.transaction
    }
}
