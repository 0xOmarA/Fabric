import FabricCore
import FabricStore
import FabricSync
import Foundation
import Testing

/// The maintained latest-event pointer's bound (DC 10.3, attack R1-P5). Weaker oracle: the expected latest
/// items are the candidates the test placed, found by the rule itself.
struct LatestEventScanTests {
    /// When the latest message is redacted and 300 reactions separate it from the previous message, the
    /// redacting commit reads at most 200 items and shows no latest item, and the `latestEventScan` job then
    /// finds the previous message in chunks; with 150 reactions the commit finds it at once and leaves no job.
    @Test func latestEventScanIsBounded() async throws {
        // Arrange
        let far = try await Self.roomWithReactions(300)
        let near = try await Self.roomWithReactions(150)

        // Act
        try await far.fixture.deliver([.redaction("r", of: "b", sender: SummaryFixture.bob)], in: far.room)
        try await near.fixture.deliver([.redaction("r", of: "b", sender: SummaryFixture.bob)], in: near.room)
        let farAfterRedaction = try await far.fixture.summary(far.room)
        let farFullSelection = try await far.fixture.read { [plaintexts = far.fixture.plaintexts, room = far.room] snapshot throws(StoreFailure) in
            try LatestEvent.select(room: room, ownUser: SummaryFixture.me, plaintext: plaintexts, words: SummaryFixture.words, in: snapshot)
        }
        let nearAfterRedaction = try await near.fixture.summary(near.room)
        let farChunks = try await far.fixture.drainScans()
        let nearChunks = try await near.fixture.drainScans()
        let farAfterScan = try await far.fixture.summary(far.room)
        let audit = try await far.fixture.audit([far.room])

        // Assert
        #expect(farAfterRedaction?.latest == LatestItemRecord.none)
        #expect(farAfterRedaction?.preview == SummaryPreview.none)
        #expect(farFullSelection.latest == .event(EventID.make("a")))
        #expect(farFullSelection.preview == .text(UserText("first")))
        #expect(farChunks == 1)
        #expect(farAfterScan?.latest == .event(EventID.make("a")))
        #expect(farAfterScan?.preview == .text(UserText("first")))
        #expect(nearAfterRedaction?.latest == .event(EventID.make("a")))
        #expect(nearChunks == 0)
        #expect(audit.isEmpty, "\(audit)")
    }

    /// A joined room holding a message, `count` reactions to it, and a newer message `b`, which is the latest.
    private static func roomWithReactions(_ count: Int) async throws -> ScanRoom {
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("scan\(count)")
        try await fixture.join(room, state: try SummaryState.room(room))
        try await fixture.deliver([.message("a", "first", sender: SummaryFixture.bob)], in: room)
        try await fixture.deliver(
            (0..<count).map { .reaction("re\($0)", to: "a", key: "k\($0)", sender: SummaryFixture.bob) }, in: room)
        try await fixture.deliver([.message("b", "second", sender: SummaryFixture.bob)], in: room)
        return ScanRoom(fixture: fixture, room: room)
    }
}

/// A store with its scanned room.
private struct ScanRoom {
    /// The store.
    let fixture: SummaryFixture
    /// The room.
    let room: RoomId
}
