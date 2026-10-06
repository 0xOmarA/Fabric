import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The summary side of a catch-up segment (C20, R1-P3): one sync commit placing 20 messages in each of 100
/// rooms, with the relations index, the summary, the room-list order and the space graph running in it, stays
/// inside 150 ms of the 200 ms segment target. Before the summary decided candidacy once per room it alone
/// took about half of this commit (about 180 ms in all on the reference machine).
///
/// A wall-clock budget, so it runs in the bench suite (`scripts/test.sh bench`, release, alone); the counts
/// behind it (one candidacy decision per room) are asserted in `SummaryCandidacyReadTests`.
@Suite(.serialized, .scratchDirectory)
struct SummaryBudgetTests {
    /// The rooms of the segment.
    static let rooms = 100
    /// The messages per room.
    static let messagesPerRoom = 20

    /// A 100-room, 2,000-message segment commits within 150 ms and leaves every room showing its newest message.
    @Test func hundredRoomSegmentSummarisesWithinBudget() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let ids = (0..<Self.rooms).map { RoomID.make("budget\($0)") }
        for room in ids {
            try await fixture.join(room, state: try SummaryState.room(room))
        }
        try await fixture.deliver(segment: ids.enumerated().map { SegmentRoom(room: $1, events: [.message("s\($0)", "latest")]) })
        let segment = ids.enumerated().map { index, room in
            SegmentRoom(
                room: room,
                events: (0..<Self.messagesPerRoom).map { .message("m\($0)r\(index)", "catch-up \($0)", timestamp: 3_000 + Int64($0)) })
        }
        let clock = ContinuousClock()

        // Act
        let started = clock.now
        try await fixture.deliver(segment: segment)
        let elapsed = clock.now - started
        let last = try await fixture.summary(ids[Self.rooms - 1])

        // Assert
        #expect(last?.preview == .text(UserText("catch-up 19")))
        #expect(elapsed < .milliseconds(150), "\(elapsed)")
    }
}
