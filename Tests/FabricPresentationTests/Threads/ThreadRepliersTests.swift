import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The replies bar's repliers (DESIGN.md C53, Slack's facepile): a thread root's row carries up to three repliers, the one
/// who replied last first, each once, and the day and time of the latest reply; a blocked sender's replies are left out,
/// as the count leaves them out (DC 9.9).
@MainActor
@Suite(.scratchDirectory)
struct ThreadRepliersTests {
    /// The room.
    nonisolated static let room = try! RoomId("!repliers:example.org")
    /// A fourth member.
    nonisolated static let carol = try! UserId("@carol:example.org")

    /// Four people reply, alice twice (first and last): the root's row names alice, the account and carol, latest first,
    /// bob (the earliest) dropped by the limit, and alice's last reply's day and time (UTC) as the latest reply.
    @Test func repliersBarShowsTheLatestThreeRepliersLatestFirst() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Repliers", members: [PresentationStore.alice, PresentationStore.bob, Self.carol])
        try await store.sync([
            TestMessage("$root", in: Self.room, from: PresentationStore.bob, body: "root", at: 1_700_000_000_000),
            Self.reply("$r1", from: PresentationStore.bob, at: 1_700_000_060_000),
            Self.reply("$r2", from: PresentationStore.alice, at: 1_700_000_120_000),
            Self.reply("$r3", from: Self.carol, at: 1_700_000_180_000),
            Self.reply("$r4", from: PresentationStore.me, at: 1_700_000_240_000),
            Self.reply("$r5", from: PresentationStore.alice, at: 1_700_000_300_000),
        ])
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)

        // Act
        await frames.run { model.statistics.applications == 1 }
        let replies = Self.replies(of: "$root", in: model)

        // Assert
        #expect(replies?.repliers.map(\.user) == [PresentationStore.alice, PresentationStore.me, Self.carol])
        #expect(replies?.day == "Nov 14")
        #expect(replies?.time == "10:18\u{202F}PM")
        await store.release()
    }

    /// A reply of `sender` in the root's thread.
    nonisolated static func reply(_ id: String, from sender: UserId, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: room, from: sender, content: #"{"msgtype":"m.text","body":"reply","m.relates_to":{"rel_type":"m.thread","event_id":"$root"}}"#,
            at: timestamp)
    }

    /// The replies summary of the row of `event` in `model`.
    static func replies(of event: String, in model: TimelineModel) -> RepliesSummary? {
        model.rows.compactMap { row -> RepliesSummary? in
            guard case .message(let message) = row.content, message.header.event.rawValue == event else {
                return nil
            }
            return message.header.replies
        }.first
    }
}
