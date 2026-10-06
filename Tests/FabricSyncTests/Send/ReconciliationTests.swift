import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Reconciliation (DC 12.6): the transaction that stores an event deletes the outgoing row it matches, by the
/// recorded event ID first and by `unsigned.transaction_id` second, and links the transaction ID to the event.
@Suite(.scratchDirectory)
struct ReconciliationTests {
    /// A placed event with the event ID the send recorded deletes the row and links the transaction to the event.
    @Test func placedEventWithTheRecordedIdDeletesTheRowAndLinksTheTransaction() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let send = try SendHarness.text("hello")
        try await harness.submit(send)
        try await harness.runEngine(until: "the send is recorded") {
            guard case .found(let record) = try await harness.outgoing(send.transaction), case .sent = record.phase else {
                return false
            }
            return true
        }

        // Act
        try await harness.sync([UnreadEvent.message("$\(send.transaction.rawValue)", from: SendHarness.me, body: "hello")], edges: try UnreadEdges.first())
        let row = try await harness.outgoing(send.transaction)
        let linked = try await harness.read { snapshot throws(StoreFailure) in try snapshot.query(LinkedEventProbe.of, send.transaction.rawValue) }

        // Assert
        #expect(row == .noRow)
        #expect(linked == ["$\(send.transaction.rawValue)"])
    }

    /// The account's own event that arrives before the send's response is matched by its `unsigned.transaction_id`.
    @Test func ownEventMatchedByTransactionIdBeforeTheResponse() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let send = try SendHarness.text("raced")
        try await harness.submit(send)
        let event = UnreadEvent(
            id: try EventId("$raced"), sender: SendHarness.me, type: "m.room.message", stateKey: nil, content: #"{"msgtype":"m.text","body":"raced"}"#,
            unsigned: #"{"transaction_id":"\#(send.transaction.rawValue)"}"#)

        // Act
        try await harness.sync([event], edges: try UnreadEdges.first())
        let row = try await harness.outgoing(send.transaction)
        let linked = try await harness.read { snapshot throws(StoreFailure) in try snapshot.query(LinkedEventProbe.of, send.transaction.rawValue) }

        // Assert
        #expect(row == .noRow)
        #expect(linked == ["$raced"])
    }

    /// Another user's event carrying the same transaction ID is never matched: the hint exists only on the sending
    /// device's own events.
    @Test func othersEventWithTheSameTransactionIdLeavesTheRow() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let send = try SendHarness.text("mine")
        try await harness.submit(send)
        let event = UnreadEvent(
            id: try EventId("$theirs"), sender: UnreadFixture.alice, type: "m.room.message", stateKey: nil, content: #"{"msgtype":"m.text","body":"x"}"#,
            unsigned: #"{"transaction_id":"\#(send.transaction.rawValue)"}"#)

        // Act
        try await harness.sync([event], edges: try UnreadEdges.first())
        let row = try await harness.outgoing(send.transaction)

        // Assert
        guard case .found(let record) = row else {
            Issue.record("the row was reconciled with another user's event")
            return
        }
        #expect(record.phase == .queued)
    }
}

/// The event an own transaction ID is linked to.
enum LinkedEventProbe: StoreQuery {
    /// By transaction ID.
    case of

    /// The transaction ID.
    typealias Bindings = String
    /// The event ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT er.event_id FROM event_txn AS t JOIN event_ref AS er ON er.event_nid = t.event_nid WHERE t.txn_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
