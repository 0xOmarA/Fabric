import FabricAPI
import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Receipt storage and resolution, other users' receipt traffic and the own-marker intent (DC 11.1, 11.5;
/// C43, R1-P5, BB 4.2).
@Suite(.scratchDirectory)
struct ReceiptTests {
    /// The room every test uses.
    static let room = try! RoomId("!receipts:example.org")

    /// An own receipt for an event the store has not placed yet is stored unresolved and moves nothing; the
    /// batch that places the event resolves it in the same transaction, so the counts drop then (C43).
    @Test func receiptBeforeEventResolvesOnPlacement() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$m3"))
        let rowBefore = try await fixture.receiptRow(Self.room, user: UnreadFixture.me)
        let countsBefore = try await fixture.mainCounts(Self.room)

        // Act
        try await fixture.sync(Self.room, [.message("$m2"), .message("$m3")], edges: try UnreadEdges.next(since: 1, limit: 20))
        let rowAfter = try await fixture.receiptRow(Self.room, user: UnreadFixture.me)
        let countsAfter = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(rowBefore.map(\.event) == ["$m3"])
        #expect(rowBefore.first?.resolved == nil)
        #expect(countsBefore.unread == .exact(1))
        #expect(rowAfter.first?.resolved == (try await fixture.key(of: try EventId("$m3"))))
        #expect(countsAfter.unread == .exact(0))
    }

    /// Random interleavings of placements (sync batches, limited batches leaving gaps, gap fills) and receipts
    /// of the account and of another user naming placed and unplaced events: after every step each receipt
    /// row names the latest receipt's event, and its resolved key is the greatest main-sequence key among the
    /// events its receipts named while placed and the events placed while a receipt named them (DC 11.1, 7.3
    /// step 5), and it never decreases (DC 20.4). Weaker oracle: the expected keys come from the script.
    @Test(arguments: Array(UInt64(1)...12))
    func receiptForUnplacedEventResolvesAtPlacement(seed: UInt64) async throws {
        // Arrange
        var driver = try await ReceiptDriver.start(seed: seed)
        var violations: [String] = []

        // Act
        for step in 0..<40 {
            try await driver.step()
            violations += try await driver.violations().map { "step \(step): \($0)" }
        }

        // Assert
        #expect(violations.isEmpty, "seed \(seed): \(violations.prefix(2))")
    }

    /// Another user's receipt is stored and marks only `othersReceipts`: the commit carries no `receipts` or
    /// `unreadCounts` mark, so the counts projection does not run and no count changes (attack R1-P5).
    @Test func othersReceiptsCostNoRecount() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$m1"), .message("$m2")], edges: try UnreadEdges.first())

        // Act
        let record = try await fixture.receipt(Self.room, from: UnreadFixture.bob, at: try EventId("$m2"))
        let counts = try await fixture.mainCounts(Self.room)
        let stored = try await fixture.receiptRow(Self.room, user: UnreadFixture.bob)

        // Assert
        #expect(record.changes.scopes(of: .othersReceipts) == [.room(Self.room)])
        #expect(record.changes.scopes(of: .receipts).isEmpty)
        #expect(record.changes.scopes(of: .unreadCounts).isEmpty)
        #expect(counts.unread == .exact(2))
        #expect(stored.map(\.event) == ["$m2"])
    }

    /// A `sync.publishMarker` intent the server refused for good keeps its failed row and does not block the next
    /// mark-read of the same marker: a new intent publishes the newer receipt (backbone 4.2 `intent_live_key`, attack
    /// R3-INTEGRITY-06), and no timer is left behind.
    @Test func refusedReceiptLeavesItsFailedRowAndTheNextMarkReadIsSent() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1"), .message("$m2")], edges: try UnreadEdges.first())
        harness.server.rejectNext(.forbidden, status: 403)
        let refused = try await harness.submitImportingIntent(
            MarkReadCommand(room: Self.room, event: try EventId("$m1"), thread: .unthreaded, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)))
        let refusal = try await harness.run(refused)
        let afterRefusal = try await harness.markerIntents()

        // Act
        try await harness.submitAndImport(
            MarkReadCommand(room: Self.room, event: try EventId("$m2"), thread: .unthreaded, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)))
        try await harness.publish()
        let states = try await harness.markerIntents()
        let counts = try await harness.fixture.mainCounts(Self.room)

        // Assert
        #expect(refusal == .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))
        #expect(afterRefusal == [.failed])
        #expect(
            harness.server.received.map(\.path) == [
                "/_matrix/client/v3/rooms/!receipts:example.org/receipt/m.read/$m1",
                "/_matrix/client/v3/rooms/!receipts:example.org/receipt/m.read/$m2",
            ])
        #expect(states == [.failed])
        #expect(counts.unread == .exact(0))
        #expect(harness.time.sleeperCount == 0)
    }
}
