import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The functional clause of the wall-clock `SummaryBudgetTests` as a deterministic check (scripts/coverage-suspended.txt;
/// DC 10.3): one sync commit placing 20 messages in each of many rooms leaves every room previewing its newest
/// message. The budget suite's 100 rooms become 12 here, so the joins that set the rooms up stay within a unit test's
/// time; each room's preview is decided on its own, so the count of rooms changes nothing the test checks.
@Suite(.scratchDirectory)
struct SegmentPreviewTests {
    /// After a first message in every room, a 12-room segment of 20 messages per room leaves the last room's preview at
    /// "catch-up 19", its newest message, and the first room's too.
    @Test func manyRoomSegmentLeavesEachRoomPreviewingItsNewestMessage() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let ids = (0..<12).map { RoomID.make("segment\($0)") }
        for room in ids {
            try await fixture.join(room, state: try SummaryState.room(room))
        }
        try await fixture.deliver(segment: ids.enumerated().map { SegmentRoom(room: $1, events: [.message("s\($0)", "latest")]) })
        let segment = ids.enumerated().map { index, room in
            SegmentRoom(room: room, events: (0..<20).map { .message("m\($0)r\(index)", "catch-up \($0)", timestamp: 3_000 + Int64($0)) })
        }

        // Act
        try await fixture.deliver(segment: segment)
        let last = try await fixture.summary(ids[11])
        let first = try await fixture.summary(ids[0])

        // Assert
        #expect(last?.preview == .text(UserText("catch-up 19")))
        #expect(first?.preview == .text(UserText("catch-up 19")))
    }
}
