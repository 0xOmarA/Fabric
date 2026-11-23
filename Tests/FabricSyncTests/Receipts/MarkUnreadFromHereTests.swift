import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Mark Unread from Here (Slack's Mark unread, U and Option-click): `setMarkedUnread` with a message makes the room
/// unread from that message. The counts and the New line move to it at import, the server receives only the room's own
/// `m.marked_unread` document with the boundary inside it, no receipt and no read marker moves, PN's read position stays
/// where the receipts put it, and the next own receipt that moves forward reads the room again.
@Suite(.scratchDirectory)
struct MarkUnreadFromHereTests {
    /// The room every test uses.
    static let room = try! RoomId("!markers:example.org")
    /// The room's five messages from another member, oldest first.
    static let fiveMessages = (1...5).map { UnreadEvent.message("$m\($0)") }

    /// From the third-newest of five read messages: three count, the line sits above `$m3`, the flag is set, and the one
    /// request is the room account data `{"unread": true, "fabric.unread_from": "$m3"}`.
    @Test func markingFromTheThirdNewestCountsThreeAndPublishesOnlyTheFlag() async throws {
        // Arrange
        let harness = try await Self.readRoom()
        let before = try await harness.fixture.mainCounts(Self.room)

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .yes, from: try EventId("$m3")))
        let after = try await harness.fixture.counts(Self.room)
        let first = try await Self.firstUnread(harness)
        try await harness.publish()

        // Assert
        guard case .counted(let counts) = after else {
            Issue.record("the room has no counts: \(after)")
            return
        }
        #expect(before.unread == .exact(0))
        #expect(counts.main.unread == .exact(3))
        #expect(counts.markedUnread == .yes)
        #expect(first == "$m3")
        #expect(harness.server.received.map(\.path) == [MarkerCommandTests.markedUnreadPath])
        #expect(harness.server.accountDataWrites == [Self.markedUnread(from: "$m3")])
        #expect(try await harness.fixture.auditMatches(Self.room))
    }

    /// The notification ledger's read position never goes back: it stays at the own receipt while the counts show the
    /// marked messages, so marking a room unread notifies nothing again.
    @Test func theLedgersReadPositionStaysAtTheReceipt() async throws {
        // Arrange
        let harness = try await Self.readRoom()
        let receiptKey = try await harness.fixture.orderKey(of: "$m5")

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .yes, from: try EventId("$m3")))
        let position = try await harness.fixture.position(Self.room, scope: .main)

        // Assert
        guard case .at(let at) = position else {
            Issue.record("no read position: \(position)")
            return
        }
        #expect(at.term == .receipt)
        #expect(at.key == receiptKey)
    }

    /// A new message read by an own receipt that moves forward reads the room again: nothing counts, no line, no flag.
    @Test func anOwnReceiptThatMovesForwardReadsTheRoomAgain() async throws {
        // Arrange
        let harness = try await Self.readRoom()
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .yes, from: try EventId("$m3")))

        // Act
        try await harness.fixture.sync(Self.room, [UnreadEvent.message("$m6")], edges: try UnreadEdges.next(since: 1, limit: 20))
        try await harness.fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$m6"))
        let after = try await harness.fixture.counts(Self.room)
        let first = try await Self.firstUnread(harness)

        // Assert
        guard case .counted(let counts) = after else {
            Issue.record("the room has no counts: \(after)")
            return
        }
        #expect(counts.main.unread == .exact(0))
        #expect(counts.markedUnread == .no)
        #expect(first == nil)
    }

    /// A message the store has not placed cannot be a boundary: the room is marked unread as a whole, as Mark as Unread
    /// marks it, and the document carries no boundary.
    @Test func anUnplacedMessageMarksTheRoomAsAWhole() async throws {
        // Arrange
        let harness = try await Self.readRoom()

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .yes, from: try EventId("$elsewhere")))
        let after = try await harness.fixture.counts(Self.room)
        try await harness.publish()

        // Assert
        guard case .counted(let counts) = after else {
            Issue.record("the room has no counts: \(after)")
            return
        }
        #expect(counts.main.unread == .exact(0))
        #expect(counts.markedUnread == .yes)
        #expect(harness.server.accountDataWrites == [MarkerCommandTests.markedUnread(true)])
    }

    /// A boundary another of the account's devices published arrives with the flag in `/sync` and moves the counts here
    /// too; a client that sets the flag again without one leaves the room unread as a whole.
    @Test func aBoundaryFromAnotherDeviceMovesTheCountsHere() async throws {
        // Arrange
        let harness = try await Self.readRoom()

        // Act
        try await harness.fixture.setRoomAccountData(
            Self.room, type: "m.marked_unread", content: #"{"unread":true,"fabric.unread_from":"$m4"}"#)
        let marked = try await harness.fixture.mainCounts(Self.room)
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":true}"#)
        let whole = try await harness.fixture.mainCounts(Self.room)

        // Assert
        #expect(marked.unread == .exact(2))
        #expect(whole.unread == .exact(0))
    }

    /// A harness whose room holds five messages from another member, read by an own receipt at the newest.
    private static func readRoom() async throws -> MarkerHarness {
        let harness = try await MarkerHarness.make(room: room)
        try await harness.fixture.sync(room, fiveMessages, edges: try UnreadEdges.first())
        try await harness.fixture.receipt(room, from: UnreadFixture.me, at: try EventId("$m5"))
        return harness
    }

    /// The first unread message of the room's main timeline, as the New line and Jump to First Unread read it.
    private static func firstUnread(_ harness: MarkerHarness) async throws -> String? {
        try await harness.fixture.read { snapshot throws(StoreFailure) in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return nil
            }
            return try UnreadStart.firstEvent(room: nid, roomId: room, account: UnreadFixture.me, in: snapshot)?.rawValue
        }
    }

    /// The body of an `m.marked_unread` write set from `event`.
    private static func markedUnread(from event: String) -> JSONObject {
        JSONObject(members: [JSONObject.Member(key: "unread", value: .bool(true)), JSONObject.Member(key: "fabric.unread_from", value: .string(event))])
    }
}
