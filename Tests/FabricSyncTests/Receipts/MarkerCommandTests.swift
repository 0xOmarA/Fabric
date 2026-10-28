import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The own-marker commands from import to the server (DC 11.5): the local echo, the coalescing outbox and
/// the requests `sync.publishMarker` sends.
@Suite(.scratchDirectory)
struct MarkerCommandTests {
    /// The room every test uses.
    static let room = try! RoomId("!markers:example.org")

    /// The receipt's local echo is applied in the import transaction: the counts drop before any request is
    /// sent, and one pending intent waits to publish it.
    @Test func markReadEchoDropsCountsInTheImportTransaction() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1"), .message("$m2"), .message("$m3")], edges: try UnreadEdges.first())

        // Act
        try await harness.submitAndImport(Self.markRead("$m2"))
        let counts = try await harness.fixture.mainCounts(Self.room)
        let intents = try await harness.markerIntents()

        // Assert
        #expect(counts.unread == .exact(1))
        #expect(intents == [.pending])
        #expect(harness.server.requests.isEmpty)
    }

    /// The reset the app submits whenever the user opens a room (PN 1.11.3) changes nothing for a room that is not
    /// marked unread: no account-data write, no intent and no request.
    @Test func markedUnreadResetOfAnUnmarkedRoomPublishesNothing() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        let intents = try await harness.markerIntents()

        // Assert
        #expect(intents.isEmpty)
        #expect(harness.server.requests.isEmpty)
    }

    /// Once the server's own `unread: false` arrives after a local clear, the flag is the account's again and
    /// opening the room publishes nothing.
    @Test func resetAfterTheServerConfirmedTheClearPublishesNothing() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":true}"#)
        try await harness.fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$m1"))
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":false}"#)

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        let intents = try await harness.markerIntents()

        // Assert
        #expect(intents.isEmpty)
        #expect(harness.server.requests.isEmpty)
    }

    /// An own unthreaded receipt from another client that clears nothing, because the server's document already said
    /// `unread: false`, leaves the flag the account's: opening the room afterwards publishes nothing.
    @Test func resetAfterAReceivedOwnReceiptThatClearedNothingPublishesNothing() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":false}"#)
        try await harness.fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$m1"))

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        let intents = try await harness.markerIntents()

        // Assert
        #expect(intents.isEmpty)
        #expect(harness.server.requests.isEmpty)
    }

    /// A batch whose own unthreaded receipt clears a set flag and whose `m.marked_unread` document says `unread: false`
    /// is applied receipts first: the server's document, stored after the clear in the same transaction, makes the flag
    /// the account's, so opening the room afterwards publishes nothing.
    @Test func resetAfterABatchWhoseServerDocumentFollowsItsReceiptPublishesNothing() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":true}"#)
        try await harness.fixture.receiptThenRoomAccountData(
            Self.room, from: UnreadFixture.me, at: try EventId("$m1"), type: "m.marked_unread", content: #"{"unread":false}"#)

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        let intents = try await harness.markerIntents()

        // Assert
        #expect(intents.isEmpty)
        #expect(harness.server.requests.isEmpty)
    }

    /// The body of an `m.marked_unread` write.
    static func markedUnread(_ unread: Bool) -> JSONObject {
        JSONObject(members: [JSONObject.Member(key: "unread", value: .bool(unread))])
    }

    /// A mark-read command at an event of the room's timeline.
    static func markRead(_ event: String) -> MarkReadCommand {
        MarkReadCommand(room: room, event: try! EventId(event), thread: .unthreaded, receipt: .read, evidence: ReadEvidence(userAction: .notificationAction))
    }
}
