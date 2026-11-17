import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Where a receipt and the read marker land when the events after the newest row a person read draw no row (the owner's
/// report R18): on the newest event the Mac holds, so the server's count and the person's other devices stop counting
/// what this Mac shows read; never past a message, an activity line or a thread's reply the person was not shown.
@Suite(.scratchDirectory)
struct FoldedTailReceiptTests {
    /// The room every test uses.
    static let room = try! RoomId("!markers:example.org")

    /// Bob's message read, followed by a reaction this Mac cannot decrypt, an edit and a reaction in the clear: the
    /// receipt and the read marker name the newest of them, and nothing counts.
    @Test func aReceiptAtTheLastRowMovesOverTheReactionsAndEditsAfterIt() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(
            Self.room,
            [
                .message("$m1"), Self.unreadable("$r1", relation: #"{"rel_type":"m.annotation","event_id":"$m1","key":"+1"}"#),
                Self.unreadable("$e1", relation: #"{"rel_type":"m.replace","event_id":"$m1"}"#),
                Self.unreadable("$p1", relation: #"{"rel_type":"m.reference","event_id":"$m1"}"#), .reaction("$r2", to: try EventId("$m1")),
            ], edges: try UnreadEdges.first())

        // Act
        try await harness.submitAndImport(MarkerCommandTests.markRead("$m1"))
        try await harness.submitAndImport(SetFullyReadCommand(room: Self.room, event: try EventId("$m1")))
        try await harness.publish()
        let counts = try await harness.fixture.mainCounts(Self.room)

        // Assert
        #expect(MarkerCommandTests.byPath(harness.server.received) == [MarkerCommandTests.fullyRead("$r2"), MarkerCommandTests.receipt("m.read", "$r2")])
        #expect(counts.unread == .exact(0))
    }

    /// The same tail with the person's own message among it: the receipt still names the newest event from someone else.
    @Test func ownEventsInTheTailAreCrossedAndNeverNamed() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(
            Self.room,
            [
                .message("$m1"), Self.unreadable("$r1", relation: #"{"rel_type":"m.annotation","event_id":"$m1","key":"+1"}"#),
                .message("$own", from: UnreadFixture.me),
            ], edges: try UnreadEdges.first())

        // Act
        try await harness.submitAndImport(MarkerCommandTests.markRead("$m1"))
        try await harness.publish()

        // Assert
        #expect(harness.server.received == [MarkerCommandTests.receipt("m.read", "$r1")])
    }

    /// A message, an activity line or a thread's reply after the hidden events stops the move: the receipt stays at the
    /// row the person read, and what they were not shown stays unread.
    @Test(arguments: [UnreadEvent.message("$after"), .topic("$after"), .threadReply("$after", root: try! EventId("$m1"))])
    func anythingDrawnAfterTheTailKeepsTheReceiptWhereItWas(_ after: UnreadEvent) async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(
            Self.room, [.message("$m1"), Self.unreadable("$r1", relation: #"{"rel_type":"m.annotation","event_id":"$m1","key":"+1"}"#), after],
            edges: try UnreadEdges.first())

        // Act
        try await harness.submitAndImport(MarkerCommandTests.markRead("$m1"))
        try await harness.submitAndImport(SetFullyReadCommand(room: Self.room, event: try EventId("$m1")))
        try await harness.publish()

        // Assert
        #expect(MarkerCommandTests.byPath(harness.server.received) == [MarkerCommandTests.fullyRead("$m1"), MarkerCommandTests.receipt("m.read", "$m1")])
    }

    /// An encrypted event from Alice that this Mac cannot decrypt, with `relation` (JSON text) in the clear.
    static func unreadable(_ id: String, relation: String) -> UnreadEvent {
        UnreadEvent(
            id: try! EventId(id), sender: UnreadFixture.alice, type: "m.room.encrypted", stateKey: nil,
            content: #"{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"AAAA","session_id":"s1","sender_key":"k","device_id":"D","m.relates_to":\#(relation)}"#)
    }
}
