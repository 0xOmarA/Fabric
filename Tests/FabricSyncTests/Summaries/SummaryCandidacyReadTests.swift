import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// What the summary reads of a commit's changed events (DC 10.3, 10.4, R1-P3): the latest-event pointer and
/// the activity key share one candidacy decision per event and stop at the first candidate, so a catch-up
/// segment of 20 messages in a room decides candidacy for one of them and builds one preview, not 20 twice.
/// The decisions are counted through the decrypted payloads the summary reads, which every decision of an
/// encrypted event costs one of.
@Suite(.scratchDirectory)
struct SummaryCandidacyReadTests {
    /// A sync commit placing 20 decrypted messages reads one payload, and the room shows the newest message
    /// with the newest timestamp as its activity.
    @Test func twentyMessageSegmentDecidesCandidacyOnce() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("reads")
        try await fixture.join(room, state: try SummaryState.room(room))
        try await fixture.deliver([.message("s", "skeleton", timestamp: 2_000)], in: room)
        let events = (0..<20).map { Self.encrypted("e\($0)", timestamp: 3_000 + Int64($0)) }
        let decryptions = (0..<20).map { Self.decryption("e\($0)", body: "secret \($0)") }
        let before = fixture.summaryReads.count

        // Act
        let commit = try await fixture.deliver(events, in: room, decrypting: decryptions)
        let reads = fixture.summaryReads.count - before
        let summary = try await fixture.summary(room)

        // Assert
        #expect(reads == 1)
        #expect(summary?.latest == .event(EventID.make("e19")))
        #expect(summary?.preview == .text(UserText("secret 19")))
        #expect(summary?.activity == ActivityKey(commit: commit.commitSeq.value, timestamp: 3_019))
    }

    /// When the newest placed message carries an older timestamp than an earlier one of the same commit and a
    /// hidden reaction carries the newest timestamp of all, the pointer takes the newest placed message and
    /// the activity key the newest candidate timestamp, never the reaction's.
    @Test func activityTakesNewestCandidateTimestampWhilePointerTakesNewestPlacement() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("skew")
        try await fixture.join(room, state: try SummaryState.room(room))
        try await fixture.deliver([.message("s", "skeleton", timestamp: 2_000)], in: room)
        let events: [TestEvent] = [
            .message("late", "late clock", timestamp: 9_000), .message("newest", "newest placed", timestamp: 4_000),
            .reaction("re", to: "late", key: "k", sender: SummaryFixture.bob, timestamp: 12_000),
        ]

        // Act
        let commit = try await fixture.deliver(events, in: room)
        let summary = try await fixture.summary(room)
        let audit = try await fixture.audit([room])

        // Assert
        #expect(summary?.latest == .event(EventID.make("newest")))
        #expect(summary?.preview == .text(UserText("newest placed")))
        #expect(summary?.activity == ActivityKey(commit: commit.commitSeq.value, timestamp: 9_000))
        #expect(audit.isEmpty, "\(audit)")
    }

    /// A Megolm event of the test sender.
    private static func encrypted(_ id: String, timestamp: Int64) -> TestEvent {
        TestEvent(
            id, type: "m.room.encrypted", sender: SummaryFixture.bob, timestamp: timestamp,
            content: ["algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AwgAEhA", "session_id": "session", "sender_key": "key", "device_id": "DEV"])
    }

    /// The decryption of `id` to a text message saying `body`.
    private static func decryption(_ id: String, body: String) -> TestDecryption {
        TestDecryption(event: EventID.make(id), type: "m.room.message", content: ["msgtype": "m.text", "body": .string(body)])
    }
}
